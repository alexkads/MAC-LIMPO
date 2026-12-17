import XCTest
@testable import MAC_LIMPO

/// Jobs customizados: formato, recusas, prévia, execução, propostas de
/// agentes, pedidos de execução e migração das categorias de nicho.
final class JobsTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!
    private var store: JobStore!
    private var runner: JobRunner!

    override func setUpWithError() throws {
        home = fm.temporaryDirectory.appendingPathComponent("maclimpo-jobs-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        home = URL(fileURLWithPath: ProjectRootsCanonical.path(home.path))
        store = JobStore(directory: home.appendingPathComponent("store"), home: home.path)
        runner = JobRunner(home: home.path, useTrash: false, runningApps: { [] })
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: home)
    }

    private func file(_ relative: String, bytes: Int = 1024, daysOld: Double = 0) throws {
        let url = home.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
        if daysOld > 0 {
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-daysOld * 86400)], ofItemAtPath: url.path)
        }
    }

    private func age(_ relative: String, days: Double) throws {
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86400)],
                             ofItemAtPath: home.appendingPathComponent(relative).path)
    }

    private func names(_ preview: JobPreview) -> [String] {
        preview.items.map { String(ProjectRootsCanonical.path($0.path).dropFirst(home.path.count + 1)) }.sorted()
    }

    private func job(_ locations: [CleaningJob.Location], rules: CleaningJob.Rules = .init(),
                     removal: CleaningJob.Removal = .trash) -> CleaningJob {
        CleaningJob(id: "test", name: "Test", locations: locations, rules: rules, removal: removal)
    }

    // MARK: - Formato

    func testJSONRoundTripsWithTheDocumentedShape() throws {
        let json = """
        {"id":"renders","name":"Renders do projeto X","where":[{"path":"~/Movies/Renders","select":"files",
        "match":["*.mov"],"recursive":true}],"rules":{"olderThanDays":30,"keepNewest":2},"removal":"delete",
        "schedule":{"weekly":"mon 09:00"},"access":{"agentsRunWithoutAsking":true}}
        """
        let decoded = try JobStore.decoder.decode(CleaningJob.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.locations, [.init(path: "~/Movies/Renders", select: .files, match: ["*.mov"], recursive: true)])
        XCTAssertEqual(decoded.rules.keepNewest, 2)
        XCTAssertEqual(decoded.removal, .delete)
        XCTAssertTrue(decoded.access.popover, "campos ausentes ficam no padrão")
        XCTAssertTrue(decoded.access.agentsRunWithoutAsking)
        let again = try JobStore.decoder.decode(CleaningJob.self, from: JobStore.encoder.encode(decoded))
        XCTAssertEqual(again, decoded)
        XCTAssertTrue(String(decoding: try JobStore.encoder.encode(decoded), as: UTF8.self).contains("\"where\""))
    }

    func testNamesIDsAndAliases() {
        var job = job([.init(path: "~/x")])
        job.name = "Renders do Projeto Ação"
        job.aliases = ["Old Name"]
        XCTAssertTrue(job.answers(to: "old name"))
        XCTAssertTrue(job.answers(to: "TEST"))
        XCTAssertEqual(CleaningJob.makeID(from: "Renders do Projeto Ação!"), "renders-do-projeto-acao")
        XCTAssertEqual(job.initials, "RP")
        XCTAssertEqual(CleaningJob.parseWeekly("mon 09:30")?.weekday, 2)
        XCTAssertNil(CleaningJob.parseWeekly("someday 25:00"))
    }

    // MARK: - Recusas

    func testRefusesTooBroadProtectedAndPersonalFolders() {
        func problem(_ location: CleaningJob.Location, rules: CleaningJob.Rules = .init()) -> CleaningJob.Problem? {
            job([location], rules: rules).problem(home: home.path)
        }
        XCTAssertEqual(problem(.init(path: "~")), .tooBroad("~"))
        XCTAssertEqual(problem(.init(path: "/")), .tooBroad("/"))
        XCTAssertEqual(problem(.init(path: "/opt/homebrew/Cellar")), .notInHome("/opt/homebrew/Cellar"))
        XCTAssertEqual(problem(.init(path: "~/*/cache")), .tooBroad("~/*/cache"))
        XCTAssertEqual(problem(.init(path: "~/Library")), .tooBroad("~/Library"))
        XCTAssertEqual(problem(.init(path: "~/Library/Caches")), .tooBroad("~/Library/Caches"))
        XCTAssertEqual(problem(.init(path: "~/Library/Keychains/x")), .protected("~/Library/Keychains/x"))
        XCTAssertEqual(problem(.init(path: "~/Library/Mail")), .protected("~/Library/Mail"))
        XCTAssertEqual(problem(.init(path: "~/.ssh")), .protected("~/.ssh"))
        XCTAssertEqual(problem(.init(path: "~/Documents")), .wipesPersonalFolder("~/Documents"))
        XCTAssertEqual(problem(.init(path: "~/Desktop", select: .itself), rules: .init(olderThanDays: 3)),
                       .wipesPersonalFolder("~/Desktop"))
        // Com filtro, a pasta pessoal vale; subpastas de Library também.
        XCTAssertNil(problem(.init(path: "~/Desktop", select: .files, match: ["Screenshot*.png"])))
        XCTAssertNil(problem(.init(path: "~/Downloads"), rules: .init(olderThanDays: 60)))
        XCTAssertNil(problem(.init(path: "~/Library/Caches/com.example.app")))
        XCTAssertNil(problem(.init(path: "~/Developer/*/test-results", select: .itself)))
        XCTAssertEqual(CleaningJob(id: "x", name: " ", locations: [.init(path: "~/a")]).problem(home: home.path), .noName)
        XCTAssertEqual(job([.init(path: "~/a")], removal: .command).problem(home: home.path), .noCommand)
        for problem in [CleaningJob.Problem.noName, .tooBroad("~"), .protected("~/.ssh"), .wipesPersonalFolder("~/Documents")] {
            XCTAssertFalse(problem.message.isEmpty)
        }
    }

    func testRefusedJobsNeverRunOrSave() async throws {
        try file("Documents/tese.pdf")
        let bad = job([.init(path: "~/Documents")])
        let preview = await runner.preview(bad)
        XCTAssertNotNil(preview.blocked)
        XCTAssertTrue(preview.items.isEmpty)
        _ = await runner.run(bad)
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent("Documents/tese.pdf").path))
        XCTAssertThrowsError(try JobStore(directory: home.appendingPathComponent("s"), home: home.path).save(
            CleaningJob(id: "x", name: "x", locations: [.init(path: "~")])))
    }

    // MARK: - Prévia e regras

    func testFilesMatchingPatternsAgeAndKeepNewest() async throws {
        try file("Movies/Renders/a.mov", daysOld: 40)
        try file("Movies/Renders/b.mov", daysOld: 35)
        try file("Movies/Renders/c.mov", daysOld: 31)
        try file("Movies/Renders/new.mov", daysOld: 2)
        try file("Movies/Renders/notes.txt", daysOld: 90)
        try file("Movies/Renders/sub/d.MOV", daysOld: 50)
        let renders = job([.init(path: "~/Movies/Renders", select: .files, match: ["*.mov"], recursive: true)],
                          rules: .init(olderThanDays: 30, keepNewest: 1))
        let preview = await runner.preview(renders)
        // new.mov fica pela idade e pelo "mais novo"; c.mov é o mais novo entre os antigos? Não: keepNewest olha todos.
        XCTAssertEqual(names(preview), ["Movies/Renders/a.mov", "Movies/Renders/b.mov", "Movies/Renders/c.mov",
                                        "Movies/Renders/sub/d.MOV"])
        XCTAssertTrue(preview.kept.contains { $0.path.hasSuffix("new.mov") })
        XCTAssertNil(preview.blocked)
    }

    func testGlobSelfAndRequiredSibling() async throws {
        try file("Developer/shop/playwright.config.ts")
        try file("Developer/shop/test-results/trace.zip", bytes: 4096)
        try file("Developer/blog/test-results/keep.txt")
        let leftovers = job([.init(path: "~/Developer/*/test-results", select: .itself)],
                            rules: .init(requiresSibling: "playwright.config.ts"))
        let preview = await runner.preview(leftovers)
        XCTAssertEqual(names(preview), ["Developer/shop/test-results"])
        XCTAssertGreaterThan(preview.total, 0)
        XCTAssertTrue(preview.kept.contains { $0.path.hasSuffix("blog/test-results") })
    }

    func testKeepNewestNeverRemovesALinkedVersion() async throws {
        for (version, days) in [("1.0", 30.0), ("2.0", 20), ("3.0", 1)] {
            try file("tool/releases/\(version)/bin", daysOld: days)
            try age("tool/releases/\(version)", days: days)
        }
        try fm.createSymbolicLink(atPath: home.appendingPathComponent("tool/current").path,
                                  withDestinationPath: home.appendingPathComponent("tool/releases/1.0").path)
        let releases = job([.init(path: "~/tool/releases")], rules: .init(keepNewest: 1))
        let found = await runner.preview(releases)
        XCTAssertEqual(names(found), ["tool/releases/2.0"])
    }

    func testSkipsWhileTheAppIsOpen() async throws {
        try file("Library/Application Support/Studio/cache/blob")
        let studio = job([.init(path: "~/Library/Application Support/Studio/cache")],
                         rules: .init(skipIfAppRunning: ["com.example.studio"]))
        let open = JobRunner(home: home.path, useTrash: false, runningApps: { ["com.example.studio"] })
        let preview = await open.preview(studio)
        XCTAssertNotNil(preview.blocked)
        XCTAssertTrue(preview.items.isEmpty)
        let closed = await runner.preview(studio)
        XCTAssertEqual(closed.items.count, 1)
    }

    func testRunRemovesOnlyWhatThePreviewShows() async throws {
        try file("cache/old.bin", bytes: 8192, daysOld: 10)
        try file("cache/fresh.bin", bytes: 8192)
        let cache = job([.init(path: "~/cache")], rules: .init(olderThanDays: 5), removal: .delete)
        let result = await runner.run(cache)
        XCTAssertEqual(result.filesRemoved, 1)
        XCTAssertGreaterThan(result.bytesRemoved, 0)
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent("cache/old.bin").path))
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent("cache/fresh.bin").path))
    }

    func testCommandRunsWithoutAShell() async throws {
        try file("build-cache/blob", bytes: 4096)
        let marker = home.appendingPathComponent("build-cache").path
        let command = CleaningJob(id: "cmd", name: "Cmd", locations: [.init(path: "~/build-cache")],
                                  removal: .command, command: ["rm", "-rf", marker + "/blob"])
        let result = await runner.run(command)
        XCTAssertTrue(result.errors.isEmpty, "\(result.errors)")
        XCTAssertGreaterThan(result.bytesRemoved, 0)
        XCTAssertFalse(fm.fileExists(atPath: marker + "/blob"))
        // `;` é argumento, não separador: nada além do comando roda.
        let hostile = CleaningJob(id: "h", name: "H", locations: [.init(path: "~/build-cache")],
                                  removal: .command, command: ["echo", "; touch \(home.path)/pwned"])
        _ = await runner.run(hostile)
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent("pwned").path))
    }

    // MARK: - Armazém, propostas e pedidos

    func testStoreSavesListsAndDeletes() throws {
        let saved = try store.save(job([.init(path: "\(home.path)/a")]))
        XCTAssertEqual(store.jobs().map(\.id), [saved.id])
        XCTAssertEqual(store.job(named: "Test")?.id, "test")
        XCTAssertEqual(store.freeID(for: "Test"), "test-2")
        store.delete(id: "test")
        XCTAssertTrue(store.jobs().isEmpty)
    }

    /// Agente propõe: vira proposta, sem permissão de rodar sozinho, até aprovar.
    func testAgentProposalsWaitForApproval() throws {
        var proposed = job([.init(path: "\(home.path)/Developer/*/test-results", select: .itself)])
        proposed.access.agentsRunWithoutAsking = true
        let proposal = try store.propose(proposed, client: "claude-code", reason: "Os traces se refazem.")
        XCTAssertTrue(store.jobs().isEmpty)
        XCTAssertEqual(store.pendingProposals().map(\.id), [proposal.id])
        XCTAssertFalse(proposal.access.agentsRunWithoutAsking, "o agente não se dá essa permissão")
        XCTAssertEqual(proposal.origin.by, "agent")
        XCTAssertEqual(proposal.origin.reason, "Os traces se refazem.")
        XCTAssertThrowsError(try store.propose(job([.init(path: "~")]), client: nil, reason: nil))

        try store.approve(proposal)
        XCTAssertEqual(store.jobs().map(\.id), [proposal.id])
        XCTAssertTrue(store.pendingProposals().isEmpty)
    }

    func testRunRequestsAreAnsweredOrExpire() throws {
        let request = try store.request(jobID: "test", client: "codex")
        XCTAssertEqual(store.pendingRequests().map(\.id), [request.id])
        store.respond(to: request, with: .init(status: "declined", freedBytes: 0, items: 0, errors: [], finished: Date()))
        XCTAssertTrue(store.pendingRequests().isEmpty)
        XCTAssertEqual(store.response(for: request.id)?.status, "declined")
        XCTAssertNil(store.response(for: request.id), "a resposta é lida uma vez")

        let old = JobStore.RunRequest(id: "old", jobID: "test", client: nil, created: Date().addingTimeInterval(-3600))
        try fm.createDirectory(at: store.directory.appendingPathComponent("requests"), withIntermediateDirectories: true)
        try JobStore.encoder.encode(old).write(to: store.directory.appendingPathComponent("requests/old.json"))
        XCTAssertTrue(store.pendingRequests().isEmpty)
    }

    func testHistoryKeepsTheLatestRuns() {
        for index in 0..<(JobStore.historyLimit + 5) {
            store.record(CleaningResult(category: .customJobs, bytesRemoved: Int64(index), filesRemoved: 1, errors: [],
                                        executionTime: 0, success: true), jobID: "test", by: "you")
        }
        let runs = store.runs(of: "test")
        XCTAssertEqual(runs.count, JobStore.historyLimit)
        XCTAssertEqual(runs.first?.freedBytes, Int64(JobStore.historyLimit + 4))
    }

    // MARK: - Migração das categorias de nicho

    /// Quem tinha TikTok LIVE Studio recebe o job ativo, com o nome antigo
    /// como apelido; quem não tinha nada não recebe nada.
    func testNicheCategoriesBecomeJobsOnlyWhereTheyExist() throws {
        let suite = "maclimpo-jobs-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try file("Library/Application Support/TikTok LIVE Studio/gecko_cache/blob")

        store.installMigratedTemplates(defaults: defaults, home: home.path)
        XCTAssertEqual(store.jobs().map(\.id), ["tiktok-live-studio"])
        XCTAssertEqual(store.job(named: "TikTok LIVE Studio")?.id, "tiktok-live-studio")
        XCTAssertEqual(store.job(named: "tiktokLiveStudio")?.id, "tiktok-live-studio")

        // Roda uma vez só: apagar o job não o traz de volta.
        store.delete(id: "tiktok-live-studio")
        store.installMigratedTemplates(defaults: defaults, home: home.path)
        XCTAssertTrue(store.jobs().isEmpty)
    }

    func testTemplatesAreValidAndOldNamesResolve() {
        for template in JobTemplates.all {
            XCTAssertNil(template.job.problem(), template.job.id)
            XCTAssertFalse(template.summary.isEmpty)
        }
        for old in ["TikTok LIVE Studio", "AI Agents & Test Runs", "Azure Tools", "agentRuns", "azureTools"] {
            XCTAssertTrue(JobTemplates.all.contains { $0.job.answers(to: old) }, old)
        }
    }

    /// A categoria "Seus jobs" mede só os jobs com acesso pelo popover.
    func testCustomJobsCategoryScansPopoverJobs() async throws {
        try file("cache-a/blob", bytes: 4096)
        try file("cache-b/blob", bytes: 4096)
        try store.save(CleaningJob(id: "a", name: "A", locations: [.init(path: "\(home.path)/cache-a")]))
        try store.save(CleaningJob(id: "b", name: "B", locations: [.init(path: "\(home.path)/cache-b")],
                                   access: .init(popover: false)))
        let service = JobsCleaningService(store: store, runner: runner)
        let scan = await service.scan(progress: nil)
        XCTAssertEqual(scan.items.count, 1)
        XCTAssertTrue(scan.items[0].hasPrefix("A: "))
        XCTAssertEqual(scan.pathSizes.keys.map { ($0 as NSString).lastPathComponent }, ["blob"])
        XCTAssertEqual(CleaningCategory.customJobs.removal, .trash)
    }
}

/// Agendamento: semanal e "pouco espaço".
final class JobScheduleTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    func testWeeklyRunsOncePerOccurrence() {
        let monday9 = CleaningJob.Schedule(weekly: "mon 09:00")
        // 2026-12-14 é segunda.
        let now = date("2026-12-14T10:00:00Z")
        XCTAssertTrue(JobsModel.isDue(monday9, lastRun: date("2026-12-07T09:05:00Z"), now: now, freeBytes: .max, calendar: calendar))
        XCTAssertFalse(JobsModel.isDue(monday9, lastRun: date("2026-12-14T09:01:00Z"), now: now, freeBytes: .max, calendar: calendar))
        XCTAssertFalse(JobsModel.isDue(monday9, lastRun: date("2026-12-07T09:05:00Z"), now: date("2026-12-14T08:00:00Z"),
                                       freeBytes: .max, calendar: calendar), "ainda não deu a hora")
        XCTAssertTrue(JobsModel.isDue(monday9, lastRun: .distantPast, now: date("2026-12-17T08:00:00Z"), freeBytes: .max,
                                      calendar: calendar), "nunca rodou e a hora já passou nesta semana")
    }

    func testLowSpaceRunsAtMostDaily() {
        let low = CleaningJob.Schedule(lowSpaceGB: 20)
        let now = Date()
        XCTAssertTrue(JobsModel.isDue(low, lastRun: now.addingTimeInterval(-2 * 86400), now: now, freeBytes: 10_000_000_000))
        XCTAssertFalse(JobsModel.isDue(low, lastRun: now.addingTimeInterval(-3600), now: now, freeBytes: 10_000_000_000))
        XCTAssertFalse(JobsModel.isDue(low, lastRun: .distantPast, now: now, freeBytes: 50_000_000_000))
        XCTAssertFalse(JobsModel.isDue(.init(), lastRun: .distantPast, now: now, freeBytes: 0), "manual nunca roda sozinho")
    }
}

/// Ferramentas MCP dos jobs: o agente propõe e pede; a pessoa decide.
final class JobsMCPTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!
    private var mcp: JobsMCP!

    override func setUpWithError() throws {
        home = URL(fileURLWithPath: ProjectRootsCanonical.path(
            fm.temporaryDirectory.appendingPathComponent("maclimpo-jobsmcp-\(UUID().uuidString)").path))
        try fm.createDirectory(at: home.appendingPathComponent("Developer/shop/test-results"), withIntermediateDirectories: true)
        try Data(count: 4096).write(to: home.appendingPathComponent("Developer/shop/test-results/trace.zip"))
        try Data().write(to: home.appendingPathComponent("Developer/shop/playwright.config.ts"))
        mcp = JobsMCP(store: JobStore(directory: home.appendingPathComponent("store"), home: home.path),
                      runner: JobRunner(home: home.path, useTrash: false, runningApps: { [] }),
                      client: "claude-code", defaultWait: 0)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: home)
    }

    private var definition: [String: Any] {
        ["name": "Playwright leftovers",
         "where": [["path": "\(home.path)/Developer/*/test-results", "select": "self"]],
         "rules": ["requiresSibling": "playwright.config.ts"],
         "access": ["agentsRunWithoutAsking": true]]
    }

    func testToolsAreListed() {
        let names = Set(JobsMCP.tools.compactMap { $0["name"] as? String })
        XCTAssertEqual(names, JobsMCP.names)
    }

    func testPreviewProposeApproveRunFlow() async throws {
        let preview = try await mcp.call("job_preview", ["definition": definition])
        XCTAssertGreaterThan(preview["total_bytes"] as? Int64 ?? 0, 0)

        let proposed = try await mcp.call("job_propose", ["definition": definition, "reason": "Traces se refazem."])
        XCTAssertEqual(proposed["status"] as? String, "proposed")
        let id = try XCTUnwrap(proposed["id"] as? String)
        // Proposta não roda nem aparece como job.
        let listed = try await mcp.call("jobs_list", [:])
        XCTAssertEqual((listed["jobs"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual(listed["pending_proposals"] as? [String], [id])
        do {
            _ = try await mcp.call("job_run", ["job": id])
            XCTFail("proposta não roda")
        } catch {}

        // Aprovada sem liberar agentes: job_run vira pedido e espera a pessoa.
        let proposal = try XCTUnwrap(mcp.store.pendingProposals().first)
        XCTAssertFalse(proposal.access.agentsRunWithoutAsking, "access do agente é ignorado")
        XCTAssertEqual(proposal.origin.client, "claude-code")
        try mcp.store.approve(proposal)
        let pending = try await mcp.call("job_run", ["job": id, "wait_seconds": 0])
        XCTAssertEqual(pending["status"] as? String, "pending")
        let requestID = try XCTUnwrap(pending["request_id"] as? String)
        XCTAssertTrue(fm.fileExists(atPath: home.appendingPathComponent("Developer/shop/test-results").path))

        // O popover respondeu.
        let request = try XCTUnwrap(mcp.store.pendingRequests().first)
        mcp.store.respond(to: request, with: .init(status: "ran", freedBytes: 4096, items: 1, errors: [], finished: Date()))
        let answered = try await mcp.call("job_history", ["request_id": requestID])
        XCTAssertEqual(answered["status"] as? String, "ran")

        // Liberado pela pessoa: roda direto e fica no histórico.
        var job = try XCTUnwrap(mcp.store.job(named: id))
        job.access.agentsRunWithoutAsking = true
        try mcp.store.save(job)
        let ran = try await mcp.call("job_run", ["job": "Playwright leftovers"])
        XCTAssertEqual(ran["status"] as? String, "ran")
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent("Developer/shop/test-results").path))
        let history = try await mcp.call("job_history", ["job": id])
        XCTAssertEqual((history["runs"] as? [[String: Any]])?.first?["by"] as? String, "agent:claude-code")
    }

    func testRefusalsComeBackAsToolErrors() async {
        do {
            _ = try await mcp.call("job_propose", ["definition": ["name": "All", "where": [["path": "~"]]], "reason": "x"])
            XCTFail("a home inteira é recusada")
        } catch let failure as JobsMCP.Failure {
            XCTAssertFalse(failure.message.isEmpty)
        } catch {
            XCTFail("\(error)")
        }
        do {
            _ = try await mcp.call("job_propose", ["definition": definition])
            XCTFail("reason é obrigatório")
        } catch {}
    }

    /// Atalhos e agentes que usam o nome antigo ("TikTok LIVE Studio") chegam ao job.
    func testOldCategoryNamesReachTheJobThroughScanAndClean() async throws {
        let store = JobStore(directory: home.appendingPathComponent("store"), home: home.path)
        var tiktok = JobTemplates.tiktok.job
        tiktok.locations = [.init(path: "\(home.path)/tiktok-cache")]
        try fm.createDirectory(at: home.appendingPathComponent("tiktok-cache"), withIntermediateDirectories: true)
        try Data(count: 2048).write(to: home.appendingPathComponent("tiktok-cache/blob"))
        try store.save(tiktok)
        setenv("MACLIMPO_JOBS_DIR", store.directory.path, 1)
        defer { unsetenv("MACLIMPO_JOBS_DIR") }

        XCTAssertEqual(MCPServer.jobs(in: ["categories": ["TikTok LIVE Studio"]]).map(\.id), ["tiktok-live-studio"])
        XCTAssertNoThrow(try MCPServer.categories(from: ["categories": ["TikTok LIVE Studio", "docker"]], required: true))
        let scanned = try await MCPServer().call(tool: "scan", arguments: ["categories": ["TikTok LIVE Studio"]])
        XCTAssertEqual((scanned["jobs"] as? [[String: Any]])?.first?["job"] as? String, "tiktok-live-studio")
    }
}

/// Caminho sem `/private` do macOS (o `temporaryDirectory` vem com `/var`).
enum ProjectRootsCanonical {
    static func path(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}
