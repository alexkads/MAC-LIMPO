// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Servidor MCP (Model Context Protocol) embutido no executável do app:
/// `MAC-LIMPO --mcp` fala JSON-RPC 2.0 por stdio (uma mensagem por linha) e
/// deixa Claude Desktop, Claude Code, Cursor, VS Code e outros clientes MCP
/// perguntarem quanto dá para liberar e pedirem limpezas.
///
/// Regras de segurança, as mesmas do popover:
/// - `scan`, `dev_environment` e `project_artifacts` só leem.
/// - `clean` exige as categorias pelo nome — não há "limpar tudo" — e recusa a
///   Lixeira (esvaziá-la apagaria de vez o que as outras acabaram de mandar).
///   Também recusa as de escolha um a um (emuladores, simuladores) e "Your
///   Jobs" inteira: cada job tem a sua permissão (`job_run`).
///   A limpeza total do Docker não vale aqui: as opções do processo começam
///   desligadas e nada neste modo as liga.
/// - `clean_project` só move para o Lixo pastas provadas pelo manifesto do
///   ecossistema e recusa as que um processo está usando.
/// - As ferramentas que apagam levam `destructiveHint`, para o cliente pedir a
///   aprovação do usuário antes de chamar.
struct MCPServer {
    static let argument = "--mcp"
    static let serverName = "mac-limpo"
    static let supportedProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    /// Ponto de entrada do modo `--mcp`. Não volta: lê o stdin até o fim e sai.
    /// Chamado em `MACLIMPOApp.init()`, antes de qualquer UI ou da checagem de
    /// instância única — o app aberto na barra de menus segue funcionando.
    static func runStdioAndExit() -> Never {
        // O protocolo é dono do stdout: qualquer `print` perdido no caminho
        // quebraria o JSON-RPC, então o stdout passa a ser o stderr e as
        // respostas saem por uma cópia do descritor original (que não passa
        // para o executável novo numa troca: lá o stdout volta a ser o pipe).
        let protocolOutput = dup(STDOUT_FILENO)
        _ = fcntl(protocolOutput, F_SETFD, FD_CLOEXEC)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        let session = MCPSession(input: STDIN_FILENO, output: protocolOutput)
        // Thread própria: a leitura bloqueia, e não pode ser no pool cooperativo.
        let reader = Thread { session.run() }
        reader.name = "MAC-LIMPO.MCP.reader"
        reader.qualityOfService = .userInitiated
        reader.start()
        dispatchMain()
    }

    /// Quanto uma chamada espera antes de responder com o que tem. Vários
    /// clientes desistem aos 60 s. `MACLIMPO_MCP_BUDGET=<s>` muda, para testar.
    static let replyBudget: TimeInterval = ProcessInfo.processInfo.environment["MACLIMPO_MCP_BUDGET"]
        .flatMap(TimeInterval.init) ?? 45

    /// Avisa o andamento ao cliente que mandou `progressToken` (posto pelo transporte).
    @TaskLocal static var progress: (@Sendable (_ done: Int, _ total: Int, _ message: String) -> Void)?

    /// Limpezas, uma por vez: `clean`, `clean_project` e `job_run`.
    static let destructiveGate = AsyncSemaphore(value: 1)

    /// Versão que este processo substituiu numa atualização com o servidor
    /// aberto; a próxima resposta de ferramenta avisa e limpa.
    static let resumedFrom = LockedValue<String?>(nil)

    /// O app aberto mede de novo o que um agente limpou (`rawValue` das categorias).
    static let cleanedNotification = Notification.Name("com.alexkads.MAC-LIMPO.cleanedByAgent")

    static func announceCleaned(_ categories: [String]) {
        DistributedNotificationCenter.default().postNotificationName(
            cleanedNotification, object: categories.joined(separator: "\n"), userInfo: nil, deliverImmediately: true
        )
    }

    static func cleanedCategories(from notification: Notification) -> [CleaningCategory] {
        (notification.object as? String ?? "").split(separator: "\n").compactMap { CleaningCategory(rawValue: String($0)) }
    }

    // MARK: - JSON-RPC

    /// Processa uma linha e devolve a resposta já serializada, ou nil para
    /// notificações (sem `id`).
    func handle(line: String) async -> Data? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) else {
            return Self.encode(Self.error(id: NSNull(), code: -32700, message: "Parse error"))
        }
        guard let message = object as? [String: Any] else {
            // Lotes saíram do protocolo (2025-06-18): uma mensagem por linha.
            return Self.encode(Self.error(id: NSNull(), code: -32600, message: "Invalid Request: send one message per line"))
        }
        let id = message["id"]
        guard let method = message["method"] as? String else {
            // Resposta a algo que não pedimos (o servidor não faz requisições): ignora.
            return id == nil ? nil : Self.encode(Self.error(
                id: id ?? NSNull(),
                code: -32600,
                message: "Invalid Request"
            ))
        }
        let params = message["params"] as? [String: Any] ?? [:]
        guard let id else { return nil } // notificação: initialized, cancelled...

        do {
            let result = try await dispatch(method: method, params: params)
            return Self.encode(["jsonrpc": "2.0", "id": id, "result": result])
        } catch let failure as RPCError {
            return Self.encode(Self.error(id: id, code: failure.code, message: failure.message))
        } catch {
            return Self.encode(Self.error(id: id, code: -32603, message: error.localizedDescription))
        }
    }

    struct RPCError: Error {
        let code: Int
        let message: String
    }

    private func dispatch(method: String, params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "initialize":
            if let info = params["clientInfo"] as? [String: Any], let name = info["name"] as? String {
                Self.clientName.set(name)
            }
            let requested = params["protocolVersion"] as? String ?? ""
            let version = Self.supportedProtocolVersions.contains(requested) ? requested : Self
                .supportedProtocolVersions[0]
            return [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": true]],
                "serverInfo": ["name": Self.serverName, "title": "MAC-LIMPO", "version": Self.version],
                "instructions": Self.instructions
            ]
        case "ping":
            return [:]
        case "tools/list":
            return ["tools": Self.tools + JobsMCP.tools]
        case "tools/call":
            guard let name = params["name"] as? String else {
                throw RPCError(code: -32602, message: "Missing tool name")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                var payload = try await call(tool: name, arguments: arguments)
                if let previous = Self.resumedFrom.get() {
                    Self.resumedFrom.set(nil)
                    payload["server_notice"] = "MAC-LIMPO was updated from \(previous) to \(Self.version) during this session. "
                        + "This server reloaded itself: tools and categories may have changed (tools/list, list_categories)."
                }
                return Self.toolResult(payload)
            } catch let failure as ToolError {
                // Erro da ferramenta (argumento errado, recusa): o agente lê e corrige.
                return Self.toolResult(["error": failure.message], isError: true)
            }
        default:
            throw RPCError(code: -32601, message: "Method not found: \(method)")
        }
    }

    struct ToolError: Error {
        let message: String
    }

    static func toolResult(_ payload: [String: Any], isError: Bool = false) -> [String: Any] {
        let data = (try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )) ?? Data()
        var result: [String: Any] = [
            "content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]],
            "structuredContent": payload
        ]
        if isError { result["isError"] = true }
        return result
    }

    static func error(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    static func encode(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    static let instructions = """
    MAC-LIMPO frees disk space on this Mac. Call disk_status when the disk may be full: a build, \
    install or download fails with ENOSPC / "No space left on device", or before heavy work. Use dev_environment to see which developer ecosystems \
    (Node.js, .NET, Swift/Xcode, Kotlin/Android, Flutter/Dart, Rust) are installed and how much \
    each one's caches take; scan to measure categories; project_artifacts to list a project's \
    build output (node_modules, bin/obj, .build, build, .dart_tool, .gradle…). clean and \
    clean_project delete data: show the user what scan/project_artifacts found and get their OK \
    first. Most categories move items to the Trash (restorable); categories whose "removal" is \
    "permanent" delete for good.
    """

    // MARK: - Ferramentas

    static var tools: [[String: Any]] {
        [
            [
                "name": "disk_status",
                "title": "Disk status",
                "description": """
                Free and total space of the startup disk and a pressure level: ok, low (under 40 GB free) or critical (under \
                15 GB). Includes advice on what to do next. Instant and read-only: call it when a build or install fails for \
                lack of space, or before heavy work.
                """,
                "inputSchema": ["type": "object", "properties": [String: Any]()],
                "annotations": ["readOnlyHint": true, "openWorldHint": false]
            ],
            [
                "name": "dev_environment",
                "title": "Developer environment",
                "description": """
                Detects the developer ecosystems installed on this Mac (Node.js, .NET, Swift/Xcode, Kotlin/Android, \
                Flutter/Dart, Rust), their tool versions, and how much disk each ecosystem's caches use. Read-only; measuring \
                can take a minute on large disks.
                """,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "measure": [
                            "type": "boolean",
                            "description": "Measure cache sizes (default true). false = only detect tools.",
                            "default": true
                        ]
                    ]
                ],
                "annotations": ["readOnlyHint": true, "openWorldHint": false]
            ],
            [
                "name": "scan",
                "title": "Scan cleaning categories",
                "description": "Measures how much space MAC-LIMPO can free, per category, without deleting anything. Omit categories to scan all of them (slow), or pass ids from list_categories. Answers within about 45 seconds: categories still being measured come in still_measuring, and calling scan again with them returns the rest.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "categories": categoriesSchema(description: "Category ids or names to scan. Omit for all."),
                        "group": [
                            "type": "string",
                            "enum": CleaningGroup.allCases.map(\.rawValue),
                            "description": "Only categories of this group, e.g. Development."
                        ]
                    ]
                ],
                "annotations": ["readOnlyHint": true, "openWorldHint": false]
            ],
            [
                "name": "list_categories",
                "title": "List cleaning categories",
                "description": "Lists every cleaning category with its id, group, ecosystem, what it removes and whether removal goes to the Trash or is permanent. Instant, nothing is measured.",
                "inputSchema": ["type": "object", "properties": [String: Any]()],
                "annotations": ["readOnlyHint": true, "openWorldHint": false]
            ],
            [
                "name": "clean",
                "title": "Clean categories",
                "description": """
                Cleans the named categories (required; there is no clean-all), one at a time. A long cleanup answers with \
                status "running" after about 45 seconds and keeps going: call clean again with the same categories to get the \
                result. Items go to the Trash unless the category's \
                removal is permanent (Docker prune, cargo clean, Xcode DerivedData…). The Trash itself can't be emptied here, and \
                categories with requires_user_choice (Android emulators, iOS simulators) are refused and left out of totals. \
                Ask the user before calling.
                """,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "categories": categoriesSchema(description: "Category ids or names to clean.")
                    ],
                    "required": ["categories"]
                ],
                "annotations": [
                    "readOnlyHint": false,
                    "destructiveHint": true,
                    "idempotentHint": true,
                    "openWorldHint": false
                ]
            ],
            [
                "name": "project_artifacts",
                "title": "Project build artifacts",
                "description": """
                Lists the regenerable build output inside one project folder (and its subprojects): node_modules, .next, \
                .turbo, .angular, .svelte-kit, .nuxt (Node), bin/obj (.NET), .build products (SwiftPM), build, .gradle, \
                .kotlin (Gradle/Kotlin/Android), build and .dart_tool (Flutter), dist (Python). Only folders proven by the \
                ecosystem's manifest count. Rust target/ folders are not included: use cargo clean. Read-only.
                """,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "path": [
                            "type": "string",
                            "description": "Absolute path of the project folder, inside the user's home."
                        ]
                    ],
                    "required": ["path"]
                ],
                "annotations": ["readOnlyHint": true, "openWorldHint": false]
            ],
            [
                "name": "clean_project",
                "title": "Clean project build artifacts",
                "description": """
                Moves the build artifacts project_artifacts lists to the Trash (restorable). Folders of a project that a \
                running process (dev server, Gradle daemon, Dart analyzer) is using are skipped. Ask the user before calling.
                """,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "path": [
                            "type": "string",
                            "description": "Absolute path of the project folder, inside the user's home."
                        ],
                        "artifacts": [
                            "type": "array",
                            "items": ["type": "string"],
                            "description": "Only these artifact paths (as returned by project_artifacts). Omit for all."
                        ]
                    ],
                    "required": ["path"]
                ],
                "annotations": [
                    "readOnlyHint": false,
                    "destructiveHint": true,
                    "idempotentHint": true,
                    "openWorldHint": false
                ]
            ]
        ]
    }

    /// Jobs pedidos pelo nome em `categories` (atalhos e agentes que ainda usam
    /// o nome de uma categoria que virou job, como "TikTok LIVE Studio").
    static func jobs(in arguments: [String: Any]) -> [CleaningJob] {
        let store = JobStore()
        return (arguments["categories"] as? [String] ?? []).filter { category(named: $0) == nil }.compactMap(store.job(named:))
    }

    static func onlyJobs(_ arguments: [String: Any]) -> Bool {
        (arguments["categories"] as? [String] ?? []).allSatisfy { category(named: $0) == nil }
    }

    private static func categoriesSchema(description: String) -> [String: Any] {
        ["type": "array", "items": ["type": "string"], "description": description]
    }

    /// Id estável de uma categoria: o nome do `case` (`rustTargets`).
    static func id(of category: CleaningCategory) -> String {
        String(describing: category)
    }

    /// Aceita o id (`rustTargets`) ou o nome em inglês (`Rust Targets`), sem
    /// diferenciar maiúsculas.
    static func category(named name: String) -> CleaningCategory? {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        return CleaningCategory.allCases.first { id(of: $0).lowercased() == key || $0.rawValue.lowercased() == key }
    }

    static func categories(from arguments: [String: Any], required: Bool) throws -> [CleaningCategory]? {
        guard let raw = arguments["categories"] else {
            if required {
                throw ToolError(
                    message: "categories is required: pass the ids to clean (see list_categories). There is no clean-all."
                )
            }
            return nil
        }
        guard let names = raw as? [String] else { throw ToolError(message: "categories must be an array of strings") }
        var result: [CleaningCategory] = []
        var unknown: [String] = []
        for name in names {
            if let category = category(named: name) {
                if !result.contains(category) { result.append(category) }
            } else if JobStore().job(named: name) != nil {
                // Nome de job ou de categoria antiga que virou job: tratado à parte.
                continue
            } else {
                unknown.append(name)
            }
        }
        if !unknown.isEmpty {
            throw ToolError(
                message: "Unknown categories: \(unknown.joined(separator: ", ")). Call list_categories for the ids."
            )
        }
        if required, result.isEmpty { throw ToolError(message: "categories is empty") }
        return result
    }

    /// Nome do cliente MCP, guardado no `initialize` (aparece nas propostas e no histórico).
    static let clientName = LockedValue<String?>(nil)

    func call(tool: String, arguments: [String: Any]) async throws -> [String: Any] {
        if JobsMCP.names.contains(tool) {
            do {
                return try await JobsMCP(client: Self.clientName.get()).call(tool, arguments)
            } catch let failure as JobsMCP.Failure {
                throw ToolError(message: failure.message)
            }
        }
        switch tool {
        case "disk_status":
            return DiskPressure.current().payload
        case "list_categories":
            return ["categories": CleaningCategory.allCases.map(Self.describe)]
        case "scan":
            let jobs = Self.jobs(in: arguments)
            if !jobs.isEmpty, Self.onlyJobs(arguments) {
                let mcp = JobsMCP(client: Self.clientName.get())
                var rows: [[String: Any]] = []
                for job in jobs { rows.append(mcp.payload(await mcp.runner.preview(job), job: job)) }
                return ["jobs": rows, "note": "These names are cleanup jobs now (see jobs_list)."]
            }
            var categories = try Self.categories(from: arguments, required: false) ?? CleaningCategory.allCases
            if let group = arguments["group"] as? String {
                guard let match = CleaningGroup(rawValue: group)
                else { throw ToolError(message: "Unknown group: \(group)") }
                categories = categories.filter { $0.group == match }
            }
            let (results, pending) = await ScanBoard.shared.results(for: categories, budget: Self.replyBudget)
            let total = ScanResult.totalEstimatedSize(results.values.filter { !$0.category.requiresItemChoice })
            var payload: [String: Any] = [
                "total_bytes": total,
                "total": FileSystemHelper.shared.formatBytes(total),
                "categories": categories.compactMap { category in results[category].map { Self.describe($0) } }
                    .sorted { ($0["size_bytes"] as? Int64 ?? 0) > ($1["size_bytes"] as? Int64 ?? 0) }
            ]
            Self.notePending(pending, in: &payload)
            return payload
        case "clean":
            let jobs = Self.jobs(in: arguments)
            if !jobs.isEmpty, Self.onlyJobs(arguments) {
                let mcp = JobsMCP(client: Self.clientName.get())
                var rows: [[String: Any]] = []
                for job in jobs { rows.append(try await mcp.call("job_run", ["job": job.id])) }
                return ["jobs": rows, "note": "These names are cleanup jobs now (see jobs_list)."]
            }
            let categories = try Self.categories(from: arguments, required: true) ?? []
            if categories.contains(.trash) {
                throw ToolError(
                    message: "Emptying the Trash deletes for good and isn't available to agents. The user can empty it in Finder or in MAC-LIMPO."
                )
            }
            if categories.contains(.customJobs) {
                throw ToolError(message: "Run jobs one by one with job_run: each job has its own permission for agents.")
            }
            if let category = categories.first(where: \.requiresItemChoice) {
                throw ToolError(
                    message: "\(category.rawValue) hold apps, accounts and data that can't be recreated, so agents can't clean them. The user picks them one by one in MAC-LIMPO."
                )
            }
            var cleaned: [String: Any]
            switch await CleanBoard.shared.clean(categories, budget: Self.replyBudget) {
            case let .finished(results):
                cleaned = Self.describe(cleaned: results)
            case let .running(done, pending):
                // Com jobs junto, eles esperam a limpeza terminar: na próxima chamada.
                return [
                    "status": "running",
                    "categories": done.map(Self.describe),
                    "still_cleaning": pending.map(Self.id(of:)),
                    "note": "The cleanup is still running in the background. Call clean again with the same categories to get the result — it resumes this cleanup, it doesn't start another one."
                ]
            case let .busy(others):
                throw ToolError(
                    message: "Another cleanup is still running (\(others.map(Self.id(of:)).joined(separator: ", "))). Call clean with those same categories to wait for it, then ask again."
                )
            }
            if !jobs.isEmpty {
                let mcp = JobsMCP(client: Self.clientName.get())
                var rows: [[String: Any]] = []
                for job in jobs { rows.append(try await mcp.call("job_run", ["job": job.id])) }
                cleaned["jobs"] = rows
            }
            return cleaned
        case "dev_environment":
            let measure = arguments["measure"] as? Bool ?? true
            return await Self.devEnvironment(measure: measure)
        case "project_artifacts":
            let root = try Self.projectPath(arguments)
            let found = await ProjectCleaningService().artifacts(in: [root], minimumSize: 0, ignoring: Self.ownProcesses)
            let total = found.reduce(Int64(0)) { $0 + $1.size }
            return [
                "project": root,
                "total_bytes": total,
                "total": FileSystemHelper.shared.formatBytes(total),
                "artifacts": found.sorted { $0.size > $1.size }.map { item in
                    [
                        "path": item.path,
                        "kind": (item.path as NSString).lastPathComponent,
                        "size_bytes": item.size,
                        "size": FileSystemHelper.shared.formatBytes(item.size)
                    ] as [String: Any]
                },
                "note": "Folders of projects with a running process are left out. Cleaning moves them to the Trash."
            ]
        case "clean_project":
            let root = try Self.projectPath(arguments)
            var only: Set<String>?
            if let list = arguments["artifacts"] {
                guard let paths = list as? [String]
                else { throw ToolError(message: "artifacts must be an array of paths") }
                only = Set(paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
            }
            await Self.destructiveGate.acquire()
            let result = await ProjectCleaningService().cleanArtifacts(
                in: [root],
                only: only,
                minimumSize: 0,
                ignoring: Self.ownProcesses
            )
            Self.destructiveGate.release()
            Self.announceCleaned([CleaningCategory.development.rawValue])
            return [
                "project": root,
                "moved_to_trash": result.filesRemoved,
                "freed_bytes": result.bytesRemoved,
                "freed": FileSystemHelper.shared.formatBytes(result.bytesRemoved),
                "errors": result.errors,
                "note": "The space comes back when the Trash is emptied."
            ]
        default:
            throw ToolError(message: "Unknown tool: \(tool)")
        }
    }

    /// O próprio servidor e a cadeia que o abriu (o agente e o shell que ele
    /// usou) nascem com o diretório do projeto; não contam como "projeto em
    /// uso". Um `next dev` ou o daemon do Gradle são outros processos e seguem
    /// bloqueando.
    static var ownProcesses: Set<Int32> {
        var pids: Set<Int32> = [getpid()]
        var pid = getppid()
        while pid > 1, pids.insert(pid).inserted {
            guard let parent = parentPID(of: pid) else { break }
            pid = parent
        }
        return pids
    }

    static func parentPID(of pid: Int32) -> Int32? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    /// Pasta de projeto: absoluta, existente, dentro da home e não a home
    /// inteira (para a varredura geral existe a categoria Project Builds).
    static func projectPath(_ arguments: [String: Any], home: String = NSHomeDirectory()) throws -> String {
        guard let raw = arguments["path"] as? String, !raw.isEmpty else { throw ToolError(message: "path is required") }
        let expanded = (raw as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw ToolError(message: "path must be absolute") }
        let path = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath().path
        let resolvedHome = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ToolError(message: "Not a folder: \(path)")
        }
        guard ScanResult.containsPath(path, in: resolvedHome), path != resolvedHome else {
            throw ToolError(
                message: "path must be a project folder inside \(resolvedHome) (not the home folder itself). To sweep every project, scan or clean the development category."
            )
        }
        let library = (resolvedHome as NSString).appendingPathComponent("Library")
        guard !ScanResult.containsPath(path, in: library) else {
            throw ToolError(message: "~/Library isn't a project folder")
        }
        return path
    }

    // MARK: - Execução

    static func describe(_ category: CleaningCategory) -> [String: Any] {
        var info: [String: Any] = [
            "id": id(of: category),
            "name": category.rawValue,
            "group": category.group.rawValue,
            "description": category.description,
            "removal": category.removal == .trash ? "trash" : "permanent"
        ]
        if category.requiresItemChoice {
            info["requires_user_choice"] = true
        }
        if let ecosystem = DevEcosystem.ecosystem(of: category) {
            info["ecosystem"] = ecosystem.rawValue
        }
        return info
    }

    static func describe(_ result: ScanResult) -> [String: Any] {
        var info = describe(result.category)
        info["size_bytes"] = result.estimatedSize
        info["size"] = FileSystemHelper.shared.formatBytes(result.estimatedSize)
        info["items"] = Array(result.items.prefix(25))
        if result.items.count > 25 { info["more_items"] = result.items.count - 25 }
        if result.keptSize > 0 {
            info["kept_bytes"] = result.keptSize
            info["kept"] = Array(result.keptItems.prefix(10))
        }
        return info
    }

    /// Diz ao agente o que ficou medindo depois do limite da resposta.
    static func notePending(_ pending: [CleaningCategory], in payload: inout [String: Any]) {
        guard !pending.isEmpty else { return }
        payload["partial"] = true
        payload["still_measuring"] = pending.map(id(of:))
        payload["note"] = "These categories take longer and are still being measured in the background; the totals don't include them yet. Call scan again with these ids to get them."
    }

    static func describe(_ result: CleaningResult) -> [String: Any] {
        [
            "id": id(of: result.category),
            "name": result.category.rawValue,
            "removal": result.category.removal == .trash ? "trash" : "permanent",
            "freed_bytes": result.bytesRemoved,
            "freed": FileSystemHelper.shared.formatBytes(result.bytesRemoved),
            "items": result.filesRemoved,
            "errors": result.errors,
            "success": result.success
        ]
    }

    static func describe(cleaned results: [CleaningResult]) -> [String: Any] {
        let freed = results.reduce(Int64(0)) { $0 + $1.bytesRemoved }
        return [
            "status": "finished",
            "freed_bytes": freed,
            "freed": FileSystemHelper.shared.formatBytes(freed),
            "categories": results.map(describe),
            "disk": DiskPressure.current().payload,
            "note": "Items sent to the Trash free their space when the Trash is emptied."
        ]
    }

    static func devEnvironment(measure: Bool) async -> [String: Any] {
        let detections = await withTaskGroup(of: DevEcosystem.Detection.self) { group in
            for ecosystem in DevEcosystem.allCases {
                group.addTask { ecosystem.detect() }
            }
            var found: [DevEcosystem: DevEcosystem.Detection] = [:]
            for await detection in group {
                found[detection.ecosystem] = detection
            }
            return found
        }
        var measured: [CleaningCategory: ScanResult] = [:]
        var pending: [CleaningCategory] = []
        if measure {
            (measured, pending) = await ScanBoard.shared.results(
                for: DevEcosystem.allCases.flatMap(\.categories) + DevEcosystem.sharedCategories, budget: replyBudget - 5
            )
        }

        func sizes(_ categories: [CleaningCategory]) -> [[String: Any]] {
            categories.compactMap { category in
                guard let result = measured[category] else { return nil }
                return [
                    "id": id(of: category),
                    "name": category.rawValue,
                    "size_bytes": result.estimatedSize,
                    "size": FileSystemHelper.shared.formatBytes(result.estimatedSize),
                    "removal": category.removal == .trash ? "trash" : "permanent"
                ]
            }
        }

        let ecosystems: [[String: Any]] = DevEcosystem.allCases.compactMap { ecosystem in
            guard let detection = detections[ecosystem] else { return nil }
            var info: [String: Any] = [
                "id": ecosystem.rawValue,
                "name": ecosystem.displayName,
                "installed": detection.isPresent,
                "tools": detection.tools.map { tool -> [String: Any] in
                    var row: [String: Any] = ["name": tool.name, "path": tool.path]
                    if let version = tool.version { row["version"] = version }
                    return row
                }
            ]
            if measure {
                let results = ecosystem.categories.filter { !$0.requiresItemChoice }.compactMap { measured[$0] }
                let total = ScanResult.totalEstimatedSize(results)
                info["reclaimable_bytes"] = total
                info["reclaimable"] = FileSystemHelper.shared.formatBytes(total)
                info["categories"] = sizes(ecosystem.categories)
            }
            return info
        }

        var payload: [String: Any] = ["ecosystems": ecosystems]
        if measure {
            payload["shared_categories"] = sizes(DevEcosystem.sharedCategories)
            let total = ScanResult.totalEstimatedSize(measured.values.filter { !$0.category.requiresItemChoice })
            payload["total_bytes"] = total
            payload["total"] = FileSystemHelper.shared.formatBytes(total)
            notePending(pending, in: &payload)
            payload["about"] = "development (Project Builds) covers node_modules, bin/obj, .build, build, .dart_tool and .gradle under your project folders (MAC-LIMPO Settings › Project Folders); rustTargets covers Rust target/ folders."
        }
        return payload
    }
}
