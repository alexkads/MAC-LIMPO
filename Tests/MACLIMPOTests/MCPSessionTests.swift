import Synchronization
import XCTest
@testable import MAC_LIMPO

/// O transporte do servidor MCP (#48): chamadas em paralelo, cancelamento,
/// limite de tempo por resposta e a troca de executável numa atualização.
final class MCPSessionTests: XCTestCase {
    // MARK: - Transporte, com pipes e um atendente de mentira

    private final class Client {
        let toServer = Pipe()
        let fromServer = Pipe()
        private var buffer = Data()

        func send(_ json: String) {
            toServer.fileHandleForWriting.write(Data((json + "\n").utf8))
        }

        /// A próxima mensagem do servidor, ou vazio se nada chegar em `timeout`.
        func next(timeout: TimeInterval = 5) -> [String: Any] {
            let deadline = Date().addingTimeInterval(timeout)
            let descriptor = fromServer.fileHandleForReading.fileDescriptor
            while true {
                if let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer[buffer.startIndex ..< newline]
                    buffer.removeSubrange(buffer.startIndex ... newline)
                    return (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] ?? [:]
                }
                var waiting = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                let left = Int32(max(0, deadline.timeIntervalSinceNow) * 1000)
                guard left > 0, poll(&waiting, 1, left) > 0 else { return [:] }
                var chunk = [UInt8](repeating: 0, count: 65536)
                let count = read(descriptor, &chunk, chunk.count)
                guard count > 0 else { return [:] }
                buffer.append(contentsOf: chunk[0 ..< count])
            }
        }
    }

    /// Sobe uma sessão cujo atendente demora nas linhas com "slow" e devolve o id.
    private func start(_ client: Client) -> XCTestExpectation {
        let ended = expectation(description: "a sessão terminou")
        let session = MCPSession(
            input: client.toServer.fileHandleForReading.fileDescriptor,
            output: client.fromServer.fileHandleForWriting.fileDescriptor,
            environment: [MCPSession.pollVariable: "0.05"], reloader: nil
        ) { line in
            let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
            guard let id = message["id"] else { return nil }
            if line.contains("slow") { try? await Task.sleep(for: .milliseconds(400)) }
            MCPServer.progress?(1, 2, "meio")
            return MCPServer.encode(["jsonrpc": "2.0", "id": id, "result": [String: Any]()])
        }
        Thread {
            session.serve()
            ended.fulfill()
        }.start()
        return ended
    }

    private func call(_ id: Int, _ name: String, meta: String = "") -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(name)"\#(meta)}}"#
    }

    func testAToolCallDoesNotHoldTheOthers() {
        let client = Client()
        let ended = start(client)
        client.send(call(1, "slow"))
        client.send(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#)
        client.send(call(3, "fast"))
        XCTAssertEqual([client.next(), client.next(), client.next()].compactMap { $0["id"] as? Int }, [2, 3, 1])
        client.toServer.fileHandleForWriting.closeFile()
        wait(for: [ended], timeout: 5)
    }

    /// Fechar a entrada com uma chamada em andamento: ela termina e é respondida.
    func testClosingTheInputWaitsForWhatIsRunning() {
        let client = Client()
        let ended = start(client)
        client.send(call(1, "slow"))
        client.toServer.fileHandleForWriting.closeFile()
        XCTAssertEqual(client.next()["id"] as? Int, 1)
        wait(for: [ended], timeout: 5)
    }

    func testACancelledRequestGetsNoAnswer() {
        let client = Client()
        let ended = start(client)
        client.send(call(1, "slow"))
        client.send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#)
        client.send(call(2, "fast"))
        XCTAssertEqual(client.next()["id"] as? Int, 2)
        client.toServer.fileHandleForWriting.closeFile()
        wait(for: [ended], timeout: 5)
        XCTAssertTrue(client.next(timeout: 0.6).isEmpty, "o pedido cancelado não é respondido")
    }

    func testProgressGoesToWhoAskedForIt() {
        let client = Client()
        let ended = start(client)
        client.send(call(1, "fast", meta: #","_meta":{"progressToken":"abc"}"#))
        let progress = client.next()
        XCTAssertEqual(progress["method"] as? String, "notifications/progress")
        XCTAssertEqual((progress["params"] as? [String: Any])?["progressToken"] as? String, "abc")
        XCTAssertEqual(client.next()["id"] as? Int, 1)
        client.send(call(2, "fast"))
        XCTAssertEqual(client.next()["id"] as? Int, 2, "sem token, sem aviso de andamento")
        client.toServer.fileHandleForWriting.closeFile()
        wait(for: [ended], timeout: 5)
    }

    func testEnvelopeReadsIdsTokensAndCancellations() {
        let request = MCPSession.Envelope(#"{"id":"a1","method":"tools/call","params":{"_meta":{"progressToken":7}}}"#)
        XCTAssertEqual(request.id, .string("a1"))
        XCTAssertEqual(request.progressToken, .number(7))
        XCTAssertEqual(request.progressToken?.any as? Int, 7)
        let cancel = MCPSession.Envelope(#"{"method":"notifications/cancelled","params":{"requestId":"a1"}}"#)
        XCTAssertEqual(cancel.cancelled, request.id?.key)
        XCTAssertNil(MCPSession.Envelope("{lixo").method)
    }

    // MARK: - Protocolo

    func testBatchesAreRefusedAsInvalidRequests() async throws {
        let answer = await MCPServer().handle(line: #"[{"jsonrpc":"2.0","id":1,"method":"ping"}]"#)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(answer)) as? [String: Any])
        XCTAssertEqual((json["error"] as? [String: Any])?["code"] as? Int, -32600)
    }

    /// A lista de ferramentas pode mudar numa atualização com o servidor aberto.
    func testServerDeclaresThatTheToolListCanChange() async throws {
        let answer = await MCPServer().handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(answer)) as? [String: Any])
        let tools = ((json["result"] as? [String: Any])?["capabilities"] as? [String: Any])?["tools"] as? [String: Any]
        XCTAssertEqual(tools?["listChanged"] as? Bool, true)
    }

    func testCleanedNotificationCarriesTheCategories() {
        let note = Notification(name: MCPServer.cleanedNotification, object: "Xcode Cache\nnada\nGradle Cache")
        XCTAssertEqual(MCPServer.cleanedCategories(from: note), [.xcodeCache, .gradleCache])
    }

    // MARK: - Limite de tempo

    func testSlowScansAnswerPartiallyAndAreNotMeasuredTwice() async {
        // Os scanners rodam ao mesmo tempo: a anotação precisa ser atômica.
        let recorded = Mutex<[CleaningCategory]>([])
        let calls = (get: { recorded.withLock { $0 } }, ())
        let board = ScanBoard { category in
            recorded.withLock { $0.append(category) }
            if category == .rustTargets { try? await Task.sleep(for: .milliseconds(500)) }
            return ScanResult(category: category, estimatedSize: 10, itemCount: 1, items: [])
        }
        let first = await board.results(for: [.docker, .rustTargets], budget: 0.2)
        XCTAssertEqual(Array(first.done.keys), [.docker])
        XCTAssertEqual(first.pending, [.rustTargets])

        let second = await board.results(for: [.rustTargets], budget: 5)
        XCTAssertEqual(Array(second.done.keys), [.rustTargets])
        XCTAssertEqual(second.pending, [])
        XCTAssertEqual(calls.get().filter { $0 == .rustTargets }.count, 1, "a segunda chamada pega o que ficou pronto")

        // Já entregue: pedir de novo mede de novo (o tamanho pode ter mudado).
        _ = await board.results(for: [.rustTargets], budget: 5)
        XCTAssertEqual(calls.get().filter { $0 == .rustTargets }.count, 2)
    }

    func testALongCleanupIsResumedNotRepeated() async {
        let calls = LockedValue<[CleaningCategory]>([])
        let finished = LockedValue<[[CleaningCategory]]>([])
        let board = CleanBoard(cleaner: { category in
            calls.set(calls.get() + [category])
            try? await Task.sleep(for: .milliseconds(category == .rustTargets ? 500 : 10))
            return CleaningResult(category: category, bytesRemoved: 5, filesRemoved: 1)
        }, onFinish: { finished.set(finished.get() + [$0]) })

        guard case let .running(done, pending) = await board.clean([.docker, .rustTargets], budget: 0.2) else {
            return XCTFail("devia passar do limite")
        }
        XCTAssertEqual(done.map(\.category), [.docker])
        XCTAssertEqual(pending, [.rustTargets])
        XCTAssertTrue(board.isBusy)

        guard case let .busy(others) = await board.clean([.xcodeCache], budget: 0.2) else {
            return XCTFail("outra limpeza não começa por cima")
        }
        XCTAssertEqual(others, [.docker, .rustTargets])

        guard case let .finished(results) = await board.clean([.rustTargets, .docker], budget: 5) else {
            return XCTFail("a mesma chamada retoma")
        }
        XCTAssertEqual(results.map(\.category), [.docker, .rustTargets])
        XCTAssertEqual(calls.get(), [.docker, .rustTargets], "cada categoria limpa uma vez só")
        XCTAssertEqual(finished.get(), [[.docker, .rustTargets]])
        XCTAssertFalse(board.isBusy)

        // Entregue: a mesma chamada agora é uma limpeza nova.
        guard case .finished = await board.clean([.docker], budget: 5) else { return XCTFail("limpeza nova") }
        XCTAssertEqual(calls.get().count, 3)
    }

    // MARK: - Troca de executável

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("maclimpo-mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func install(_ text: String, at url: URL) throws {
        let staged = url.appendingPathExtension("novo")
        try Data(text.utf8).write(to: staged)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: staged)
    }

    func testReloaderWaitsForAStableNewExecutable() throws {
        let file = try temporaryFolder().appendingPathComponent("MAC-LIMPO")
        try install("um", at: file)
        var reloader = MCPReloader(path: file.path)
        XCTAssertNil(reloader.readyExecutable(), "o mesmo executável")

        try install("dois!", at: file)
        XCTAssertNil(reloader.readyExecutable(), "primeira olhada: pode estar pela metade")
        try install("três!!", at: file)
        XCTAssertNil(reloader.readyExecutable(), "mudou de novo")
        XCTAssertEqual(reloader.readyExecutable(), file.path)

        reloader.reject()
        XCTAssertNil(reloader.readyExecutable())
        XCTAssertNil(reloader.readyExecutable(), "o que não rodou não é tentado de novo")
    }

    func testReloaderWaitsForTheWholeBundle() throws {
        let contents = try temporaryFolder().appendingPathComponent("MAC-LIMPO.app/Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let file = contents.appendingPathComponent("MacOS/MAC-LIMPO")
        try install("um", at: file)
        var reloader = MCPReloader(path: file.path)
        try install("dois!", at: file)
        XCTAssertNil(reloader.readyExecutable())
        XCTAssertNil(reloader.readyExecutable(), "sem Info.plist o bundle não está inteiro")
        try Data("x".utf8).write(to: contents.appendingPathComponent("Info.plist"))
        XCTAssertNil(reloader.readyExecutable())
        XCTAssertEqual(reloader.readyExecutable(), file.path)
    }

    /// De verdade: o servidor aberto troca a si mesmo quando o executável muda.
    func testServerSurvivesItsExecutableBeingReplaced() throws {
        let built = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("MAC-LIMPO")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: built.path), "sem o executável ao lado dos testes")
        let server = try temporaryFolder().appendingPathComponent("MAC-LIMPO")
        try FileManager.default.copyItem(at: built, to: server)

        let client = Client()
        let process = Process()
        process.executableURL = server
        process.arguments = [MCPServer.argument]
        process.environment = ProcessInfo.processInfo.environment.merging([MCPSession.pollVariable: "0.1"]) { _, new in new }
        process.standardInput = client.toServer
        process.standardOutput = client.fromServer
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { process.terminate() }

        client.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"teste"}}}"#)
        XCTAssertEqual(client.next()["id"] as? Int, 1)

        // A atualização: outro arquivo no mesmo caminho.
        let staged = server.appendingPathExtension("novo")
        try FileManager.default.copyItem(at: built, to: staged)
        _ = try FileManager.default.replaceItemAt(server, withItemAt: staged)

        XCTAssertEqual(client.next()["method"] as? String, "notifications/tools/list_changed")
        XCTAssertTrue(process.isRunning, "o mesmo processo, com o executável novo")
        client.send(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"disk_status","arguments":{}}}"#)
        let payload = (client.next()["result"] as? [String: Any])?["structuredContent"] as? [String: Any]
        XCTAssertNotNil(payload?["level"])
        XCTAssertNotNil(payload?["server_notice"], "a primeira resposta avisa da atualização")
    }
}
