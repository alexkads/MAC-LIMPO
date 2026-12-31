// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation
import Synchronization

/// O transporte stdio do servidor MCP.
///
/// - Lê o stdin numa thread própria (bloqueia em `poll`, fora do pool
///   cooperativo) e atende cada `tools/call` numa tarefa: um `scan` longo não
///   segura o `ping` nem as outras chamadas. As demais mensagens (`initialize`,
///   `tools/list`…) são respondidas em ordem.
/// - `notifications/cancelled` cancela a tarefa do pedido, que não é respondido.
/// - Quando o cliente fecha o stdin, espera o que está em andamento (uma
///   limpeza não fica pela metade) e sai.
/// - Quando o app é atualizado com o servidor aberto, troca a si mesmo pelo
///   executável novo (`MCPReloader`): o cliente não percebe a troca, recebe
///   `notifications/tools/list_changed` e a resposta seguinte avisa da versão.
final class MCPSession: @unchecked Sendable {
    /// Passadas para o executável novo numa troca: a versão anterior e o nome do cliente.
    static let resumedVariable = "MACLIMPO_MCP_RESUMED"
    static let clientVariable = "MACLIMPO_MCP_CLIENT"
    /// Intervalo, em segundos, entre as olhadas no executável (padrão 3; os testes encurtam).
    static let pollVariable = "MACLIMPO_MCP_POLL"

    private struct State {
        var inFlight = 0
        var tasks: [String: Task<Void, Never>] = [:]
    }

    /// Atende uma linha e devolve a resposta (nil para notificações).
    typealias Handler = @Sendable (String) async -> Data?

    private let handler: Handler
    private let input: Int32
    private let output: Int32
    private let idleMilliseconds: Int32
    private let state = Mutex(State())
    private let writeLock = NSLock()
    /// Só a thread de leitura mexe. Nil = nunca troca de executável (testes).
    private var reloader: MCPReloader?

    init(input: Int32, output: Int32, environment: [String: String] = ProcessInfo.processInfo.environment,
         reloader: MCPReloader? = MCPReloader(),
         handler: @escaping Handler = { await MCPServer().handle(line: $0) }) {
        self.input = input
        self.output = output
        self.reloader = reloader
        self.handler = handler
        let seconds = environment[Self.pollVariable].flatMap(Double.init) ?? 3
        idleMilliseconds = Int32(max(0.05, seconds) * 1000)
        if let previous = environment[Self.resumedVariable] {
            unsetenv(Self.resumedVariable)
            MCPServer.resumedFrom.set(previous)
            if let client = environment[Self.clientVariable] { MCPServer.clientName.set(client) }
            unsetenv(Self.clientVariable)
        }
    }

    /// Atende até o stdin fechar e encerra o processo.
    func run() -> Never {
        // Escrever para um cliente que já fechou não pode matar uma limpeza no meio.
        signal(SIGPIPE, SIG_IGN)
        serve()
        exit(0)
    }

    /// Lê e atende até a entrada fechar e o que estava em andamento terminar.
    func serve() {
        if MCPServer.resumedFrom.get() != nil {
            // Executável novo: a lista de ferramentas pode ter mudado.
            send(["jsonrpc": "2.0", "method": "notifications/tools/list_changed"])
        }

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            var descriptor = pollfd(fd: input, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, idleMilliseconds)
            if ready == 0 {
                reloadIfUpdated(bufferIsEmpty: buffer.isEmpty)
                continue
            }
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            let count = read(input, &chunk, chunk.count)
            if count < 0, errno == EINTR || errno == EAGAIN { continue }
            guard count > 0 else { break }
            buffer.append(contentsOf: chunk[0 ..< count])
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex ..< newline], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex ... newline)
                accept(line)
            }
        }

        // O cliente foi embora: o que já começou termina.
        while state.withLock({ $0.inFlight }) > 0 || CleanBoard.shared.isBusy {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    // MARK: - Mensagens

    private func accept(_ line: String) {
        let envelope = Envelope(line)
        if envelope.method == "notifications/cancelled" {
            if let target = envelope.cancelled { state.withLock { $0.tasks[target] }?.cancel() }
            return
        }
        let finished = DispatchSemaphore(value: 0)
        let key = envelope.id?.key
        let reporter = envelope.progressToken.map { token in
            { @Sendable (done: Int, total: Int, message: String) in
                self.send(["jsonrpc": "2.0", "method": "notifications/progress", "params": [
                    "progressToken": token.any, "progress": done, "total": total, "message": message
                ] as [String: Any]])
            }
        }
        // Criada com a trava na mão: a tarefa só consegue se tirar do mapa
        // depois de ter sido posta nele.
        state.withLock { state in
            state.inFlight += 1
            let task = Task {
                let response = await MCPServer.$progress.withValue(reporter) {
                    await self.handler(line)
                }
                // Pedido cancelado não se responde.
                if let response, !Task.isCancelled { self.write(response) }
                self.state.withLock { state in
                    state.inFlight -= 1
                    if let key { state.tasks[key] = nil }
                }
                finished.signal()
            }
            if let key { state.tasks[key] = task }
        }
        // Só as chamadas de ferramenta correm em paralelo; o resto mantém a ordem.
        if envelope.method != "tools/call" { finished.wait() }
    }

    private func send(_ message: [String: Any]) {
        if let data = MCPServer.encode(message) { write(data) }
    }

    private func write(_ data: Data) {
        var bytes = [UInt8](data)
        bytes.append(0x0A)
        writeLock.lock()
        defer { writeLock.unlock() }
        var offset = 0
        while offset < bytes.count {
            let written = bytes[offset...].withUnsafeBytes { Darwin.write(output, $0.baseAddress, $0.count) }
            if written < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return
            }
            offset += written
        }
    }

    // MARK: - Troca de executável

    /// Chamado pela thread de leitura a cada intervalo sem mensagens. Só troca
    /// com tudo parado: nenhum pedido em andamento, nada lido pela metade e
    /// nenhuma limpeza em segundo plano. O que estiver no pipe fica para o
    /// executável novo ler.
    private func reloadIfUpdated(bufferIsEmpty: Bool) {
        guard bufferIsEmpty, state.withLock({ $0.inFlight }) == 0, !CleanBoard.shared.isBusy,
              let path = reloader?.readyExecutable() else { return }

        writeLock.lock()
        // O executável novo espera o protocolo no stdout, como num início normal.
        dup2(output, STDOUT_FILENO)
        setenv(Self.resumedVariable, MCPServer.version, 1)
        if let client = MCPServer.clientName.get() { setenv(Self.clientVariable, client, 1) }
        var arguments = CommandLine.arguments
        arguments[0] = path
        let cArguments = arguments.map { strdup($0) } + [nil]
        execv(path, cArguments)

        // Só chega aqui se a troca falhou: segue com o código atual.
        let reason = String(cString: strerror(errno))
        cArguments.forEach { free($0) }
        dup2(STDERR_FILENO, STDOUT_FILENO)
        unsetenv(Self.resumedVariable)
        unsetenv(Self.clientVariable)
        writeLock.unlock()
        reloader?.reject()
        FileHandle.standardError.write(Data("mac-limpo mcp: não deu para trocar pelo executável novo: \(reason)\n".utf8))
    }

    // MARK: - Leitura rasa da mensagem

    /// Um id ou token JSON-RPC: texto ou número.
    enum Token: Sendable, Equatable {
        case string(String)
        case number(Double)

        init?(_ value: Any?) {
            if let text = value as? String {
                self = .string(text)
            } else if let number = value as? NSNumber {
                self = .number(number.doubleValue)
            } else {
                return nil
            }
        }

        var key: String {
            switch self {
            case let .string(text): "s:" + text
            case let .number(number): "n:\(number)"
            }
        }

        var any: Any {
            switch self {
            case let .string(text): text
            case let .number(number): number == number.rounded() ? Int(number) : number
            }
        }
    }

    /// O que o transporte precisa saber de uma mensagem antes de entregá-la.
    struct Envelope {
        var id: Token?
        var method: String?
        var progressToken: Token?
        /// Em `notifications/cancelled`: a chave do pedido a cancelar.
        var cancelled: String?

        init(_ line: String) {
            guard let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return }
            id = Token(message["id"])
            method = message["method"] as? String
            let params = message["params"] as? [String: Any]
            progressToken = Token((params?["_meta"] as? [String: Any])?["progressToken"])
            cancelled = Token(params?["requestId"])?.key
        }
    }
}

/// Percebe que o executável do servidor foi trocado no disco (o app foi
/// atualizado) e diz quando dá para carregar o novo.
struct MCPReloader {
    /// O que distingue um arquivo de outro no mesmo caminho.
    struct Identity: Equatable {
        let device: Int32
        let inode: UInt64
        let size: Int64
        let modified: Int
    }

    let path: String
    private let launched: Identity?
    private var candidate: Identity?
    private var rejected: Identity?

    init(path: String = Bundle.main.executablePath ?? CommandLine.arguments[0]) {
        self.path = path
        launched = Self.identity(of: path)
    }

    static func identity(of path: String) -> Identity? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, access(path, X_OK) == 0 else { return nil }
        return Identity(device: info.st_dev, inode: info.st_ino, size: info.st_size, modified: info.st_mtimespec.tv_sec)
    }

    /// O caminho, quando há ali um executável diferente do que está rodando e
    /// ele estava igual na olhada anterior (uma instalação pela metade não
    /// conta). Dentro de um `.app`, espera também o `Info.plist`.
    mutating func readyExecutable() -> String? {
        guard let launched, let current = Self.identity(of: path), current != launched, current != rejected,
              bundleIsComplete() else {
            candidate = nil
            return nil
        }
        defer { candidate = current }
        return candidate == current ? path : nil
    }

    /// O executável que não quis rodar não é tentado de novo.
    mutating func reject() {
        rejected = candidate
        candidate = nil
    }

    private func bundleIsComplete() -> Bool {
        let folder = (path as NSString).deletingLastPathComponent
        guard folder.hasSuffix(".app/Contents/MacOS") else { return true }
        let plist = ((folder as NSString).deletingLastPathComponent as NSString).appendingPathComponent("Info.plist")
        return FileManager.default.fileExists(atPath: plist)
    }
}
