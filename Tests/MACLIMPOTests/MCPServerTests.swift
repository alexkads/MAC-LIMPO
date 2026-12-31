import XCTest
@testable import MAC_LIMPO

/// O servidor MCP: protocolo, recusas e a ponte com o aviso de disco.
final class MCPServerTests: XCTestCase {
    private let server = MCPServer()

    private func send(_ json: String) async throws -> [String: Any] {
        let answer = await server.handle(line: json)
        let data = try XCTUnwrap(answer)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func call(_ tool: String, _ arguments: String = "{}") async throws -> [String: Any] {
        let response =
            try await send(
                #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#
            )
        return try XCTUnwrap(response["result"] as? [String: Any])
    }

    func testInitializeNegotiatesTheVersion() async throws {
        let response =
            try await send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-03-26")
        let unknown =
            try await send(#"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        XCTAssertEqual(
            (unknown["result"] as? [String: Any])?["protocolVersion"] as? String,
            MCPServer.supportedProtocolVersions[0]
        )
    }

    func testNotificationsGetNoAnswerAndUnknownMethodsAnError() async throws {
        let note = await server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertNil(note)
        let response = try await send(#"{"jsonrpc":"2.0","id":3,"method":"nope"}"#)
        XCTAssertEqual((response["error"] as? [String: Any])?["code"] as? Int, -32601)
        let garbage = try await send("{not json")
        XCTAssertEqual((garbage["error"] as? [String: Any])?["code"] as? Int, -32700)
    }

    func testDestructiveToolsAreMarked() {
        let byName = Dictionary(uniqueKeysWithValues: MCPServer.tools.map { ($0["name"] as? String ?? "", $0) })
        XCTAssertEqual(
            Set(byName.keys),
            ["disk_status", "dev_environment", "scan", "list_categories", "clean", "project_artifacts", "clean_project"]
        )
        for name in ["clean", "clean_project"] {
            XCTAssertEqual((byName[name]?["annotations"] as? [String: Any])?["destructiveHint"] as? Bool, true, name)
        }
        for name in ["disk_status", "dev_environment", "scan", "list_categories", "project_artifacts"] {
            XCTAssertEqual((byName[name]?["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool, true, name)
        }
    }

    /// Não existe "limpar tudo", e a Lixeira (apagar de vez) fica com o usuário.
    func testCleanNeedsNamedCategoriesAndRefusesTheTrash() async throws {
        let missing = try await call("clean")
        XCTAssertEqual(missing["isError"] as? Bool, true)
        let trash = try await call("clean", #"{"categories":["Trash Bin"]}"#)
        XCTAssertEqual(trash["isError"] as? Bool, true)
        let emulators = try await call("clean", #"{"categories":["gradleCache","androidEmulators"]}"#)
        XCTAssertEqual(emulators["isError"] as? Bool, true, "emulators are chosen one by one in the app")
        for refused in ["iosSimulators", "customJobs"] {
            let answer = try await call("clean", #"{"categories":["\#(refused)"]}"#)
            XCTAssertEqual(answer["isError"] as? Bool, true, refused)
        }
        let unknown = try await call("clean", #"{"categories":["everything"]}"#)
        XCTAssertEqual(unknown["isError"] as? Bool, true)
    }

    func testCategoriesByIdOrName() {
        XCTAssertEqual(MCPServer.category(named: "rustTargets"), .rustTargets)
        XCTAssertEqual(MCPServer.category(named: "rust targets"), .rustTargets)
        XCTAssertEqual(MCPServer.category(named: ".NET SDKs"), .dotnetSdks)
        XCTAssertNil(MCPServer.category(named: "Rust"))
        // Ids únicos: o agente usa o id para pedir a limpeza.
        let ids = CleaningCategory.allCases.map(MCPServer.id(of:))
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testProjectPathMustBeAFolderInsideHome() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-home-\(UUID().uuidString)")
        let project = home.appendingPathComponent("Projects/app")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("Library/Caches"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: home) }

        XCTAssertNoThrow(try MCPServer.projectPath(["path": project.path], home: home.path))
        XCTAssertThrowsError(try MCPServer.projectPath(["path": home.path], home: home.path))
        XCTAssertThrowsError(try MCPServer.projectPath(["path": "/usr"], home: home.path))
        XCTAssertThrowsError(try MCPServer.projectPath(["path": "Projects/app"], home: home.path))
        XCTAssertThrowsError(try MCPServer.projectPath(
            ["path": home.appendingPathComponent("Library/Caches").path],
            home: home.path
        ))
        XCTAssertThrowsError(try MCPServer.projectPath([:], home: home.path))
    }

    func testDiskStatusReportsALevel() async throws {
        let result = try await call("disk_status")
        let payload = try XCTUnwrap(result["structuredContent"] as? [String: Any])
        XCTAssertNotNil(payload["level"] as? String)
        XCTAssertGreaterThan(payload["total_bytes"] as? Int64 ?? 0, 0)
    }

    /// A cadeia de processos que abriu o servidor não conta como projeto em uso.
    func testOwnProcessesIncludeTheAncestors() {
        let own = MCPServer.ownProcesses
        XCTAssertTrue(own.contains(getpid()))
        XCTAssertTrue(own.contains(getppid()))
    }
}

final class AgentConfigTests: XCTestCase {
    private let exe = "/Applications/MAC-LIMPO.app/Contents/MacOS/MAC-LIMPO"

    /// O config do Claude Desktop tem outras chaves (preferências, outros servidores).
    func testMergeKeepsEverythingElse() throws {
        let original = Data(#"{"mcpServers":{"shadcn":{"command":"npx"}},"preferences":{"x":1}}"#.utf8)
        let merged = try AgentConfig.merging(
            config: original,
            key: "mcpServers",
            entry: AgentClient.claudeDesktop.entry(command: exe),
            path: "c.json"
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: merged) as? [String: Any])
        let servers = try XCTUnwrap(json["mcpServers"] as? [String: Any])
        XCTAssertNotNil(servers["shadcn"])
        XCTAssertEqual((servers["mac-limpo"] as? [String: Any])?["args"] as? [String], ["--mcp"])
        XCTAssertEqual((json["preferences"] as? [String: Any])?["x"] as? Int, 1)
        XCTAssertEqual(AgentConfig.status(config: merged, key: "mcpServers", command: exe), .connected)
        XCTAssertEqual(AgentConfig.status(config: merged, key: "mcpServers", command: "/other"), .outdated(exe))

        let removed = try AgentConfig.removing(config: merged, key: "mcpServers", path: "c.json")
        XCTAssertEqual(AgentConfig.status(config: removed, key: "mcpServers", command: exe), .notConnected)
        XCTAssertNotNil(try ((JSONSerialization
                .jsonObject(with: removed) as? [String: Any])?["mcpServers"] as? [String: Any])?["shadcn"])
    }

    func testMissingOrEmptyFileStartsFresh() throws {
        for config in [nil, Data(), Data("  \n".utf8)] {
            let merged = try AgentConfig.merging(
                config: config,
                key: "servers",
                entry: AgentClient.vscode.entry(command: exe),
                path: "mcp.json"
            )
            let json = try JSONSerialization.jsonObject(with: merged) as? [String: Any]
            let entry = (json?["servers"] as? [String: Any])?["mac-limpo"] as? [String: Any]
            XCTAssertEqual(entry?["type"] as? String, "stdio")
        }
    }

    /// JSON com comentários (VS Code aceita) não é sobrescrito.
    func testCommentedJSONIsRefused() {
        let jsonc = Data("{\n // meus servidores\n \"servers\": {}\n}".utf8)
        XCTAssertThrowsError(try AgentConfig.merging(config: jsonc, key: "servers", entry: [:], path: "mcp.json"))
    }

    func testClaudeHooksOnlyTouchTheirOwnEntries() throws {
        let original = Data(
            #"{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"/x/cc-status"}]}]},"model":"opus"}"#
                .utf8
        )
        XCTAssertFalse(ClaudeHooks.isInstalled(settings: original))
        let installed = try ClaudeHooks.installing(settings: original, executable: exe)
        XCTAssertTrue(ClaudeHooks.isInstalled(settings: installed))
        // Instalar de novo troca, não duplica.
        let again = try ClaudeHooks.installing(settings: installed, executable: exe)
        let hooks =
            try XCTUnwrap((JSONSerialization.jsonObject(with: again) as? [String: Any])?["hooks"] as? [String: Any])
        XCTAssertEqual((hooks["SessionStart"] as? [Any])?.count, 2)
        XCTAssertEqual((hooks["UserPromptSubmit"] as? [Any])?.count, 1)

        let removed = try ClaudeHooks.removing(settings: again)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: removed) as? [String: Any])
        let left = try XCTUnwrap(json["hooks"] as? [String: Any])
        XCTAssertEqual((left["SessionStart"] as? [Any])?.count, 1)
        XCTAssertNil(left["UserPromptSubmit"])
        XCTAssertEqual(json["model"] as? String, "opus")
    }

    func testHookCommandQuotesThePath() {
        XCTAssertEqual(
            ClaudeHooks.command(executable: "/Apps/My App/MAC-LIMPO", event: .prompt),
            "'/Apps/My App/MAC-LIMPO' --disk-status --hook=prompt"
        )
    }
}

final class DiskPressureTests: XCTestCase {
    private let gb: Int64 = 1_000_000_000

    func testLevels() {
        XCTAssertEqual(DiskPressure.level(free: 5 * gb), .critical)
        XCTAssertEqual(DiskPressure.level(free: 20 * gb), .low)
        XCTAssertEqual(DiskPressure.level(free: 100 * gb), .ok)
    }

    /// Início de sessão: avisa com o disco baixo; cada mensagem: só no crítico
    /// e sem repetir dentro de 30 minutos.
    func testHookContext() {
        let low = DiskPressure(free: 20 * gb, total: 500 * gb)
        let critical = DiskPressure(free: 5 * gb, total: 500 * gb)
        let fine = DiskPressure(free: 200 * gb, total: 500 * gb)
        let now = Date()

        XCTAssertNil(fine.hookContext(for: .session, lastWarning: nil))
        XCTAssertNotNil(low.hookContext(for: .session, lastWarning: nil))
        XCTAssertNil(low.hookContext(for: .prompt, lastWarning: nil))
        XCTAssertTrue(critical.hookContext(for: .prompt, lastWarning: nil)?.contains("CRITICAL") == true)
        XCTAssertNil(critical.hookContext(for: .prompt, lastWarning: now.addingTimeInterval(-60), now: now))
        XCTAssertNotNil(critical.hookContext(for: .prompt, lastWarning: now.addingTimeInterval(-31 * 60), now: now))
        XCTAssertTrue(critical.hookContext(for: .session, lastWarning: nil)?.contains("project_artifacts") == true)
    }

    func testNotificationCadence() {
        let now = Date()
        XCTAssertFalse(DiskPressureMonitor.shouldNotify(level: .low, previous: .ok, lastNotified: nil, now: now))
        XCTAssertTrue(DiskPressureMonitor.shouldNotify(level: .critical, previous: .ok, lastNotified: nil, now: now))
        // Oscilando no limite: não pisca.
        XCTAssertFalse(DiskPressureMonitor.shouldNotify(
            level: .critical,
            previous: .low,
            lastNotified: now.addingTimeInterval(-60),
            now: now
        ))
        // Parado no crítico: de novo só depois de 6 h.
        XCTAssertFalse(DiskPressureMonitor.shouldNotify(
            level: .critical,
            previous: .critical,
            lastNotified: now.addingTimeInterval(-3600),
            now: now
        ))
        XCTAssertTrue(DiskPressureMonitor.shouldNotify(
            level: .critical,
            previous: .critical,
            lastNotified: now.addingTimeInterval(-7 * 3600),
            now: now
        ))
    }
}

final class DevEcosystemTests: XCTestCase {
    /// Uma categoria em um ecossistema só, e nunca também nas compartilhadas.
    func testCategoriesBelongToOneEcosystem() {
        let owned = DevEcosystem.allCases.flatMap(\.categories)
        XCTAssertEqual(Set(owned).count, owned.count)
        XCTAssertTrue(Set(owned).isDisjoint(with: DevEcosystem.sharedCategories))
        for category in owned + DevEcosystem.sharedCategories {
            XCTAssertEqual(category.group, .development, category.rawValue)
        }
        XCTAssertEqual(DevEcosystem.ecosystem(of: .kotlinNative), .kotlin)
        XCTAssertEqual(DevEcosystem.ecosystem(of: .dartAnalysis), .flutter)
    }

    func testVersionLine() {
        XCTAssertEqual(DevEcosystem.versionLine(output: "v24.1.0\n", error: ""), "v24.1.0")
        XCTAssertEqual(
            DevEcosystem.versionLine(output: "", error: "openjdk version \"21\" 2023\nmore"),
            "openjdk version \"21\" 2023"
        )
        XCTAssertEqual(
            DevEcosystem
                .versionLine(
                    output: "\n------------------------------------------------------------\nGradle 9.1\n",
                    error: ""
                ),
            "Gradle 9.1"
        )
    }

    func testLocateIgnoresMissingCommands() {
        XCTAssertNil(DevEcosystem.locate("definitely-not-a-tool-\(UUID().uuidString)", in: ["/usr/bin"]))
        XCTAssertEqual(DevEcosystem.locate("ls", in: ["/nonexistent", "/bin"]), "/bin/ls")
    }
}
