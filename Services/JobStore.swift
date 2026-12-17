// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Os jobs no disco. O popover e o servidor MCP (outro processo) conversam só
/// por estes arquivos:
///
/// ```
/// jobs/<id>.json             jobs ativos
/// jobs/proposals/<id>.json   propostos por agentes, esperando aprovação
/// jobs/requests/<uuid>.json  pedidos de execução de agentes, esperando confirmação
/// jobs/results/<uuid>.json   resposta a um pedido (rodou, recusado)
/// jobs/history/<id>.json     últimas execuções de cada job
/// ```
struct JobStore: Sendable {
    let directory: URL
    /// Home contra a qual as recusas são conferidas (os testes usam uma falsa).
    let home: String

    static var defaultDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["MACLIMPO_JOBS_DIR"] {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MAC-LIMPO/jobs")
    }

    init(directory: URL = JobStore.defaultDirectory, home: String = NSHomeDirectory()) {
        self.directory = directory
        self.home = home
    }

    private var proposals: URL { directory.appendingPathComponent("proposals") }
    private var requests: URL { directory.appendingPathComponent("requests") }
    private var results: URL { directory.appendingPathComponent("results") }
    private var history: URL { directory.appendingPathComponent("history") }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    // MARK: - Jobs

    func jobs() -> [CleaningJob] {
        load(CleaningJob.self, in: directory).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func job(named name: String) -> CleaningJob? {
        jobs().first { $0.answers(to: name) }
    }

    /// Grava (ou troca) um job. Recusa o que não passa na checagem de segurança.
    @discardableResult
    func save(_ job: CleaningJob) throws -> CleaningJob {
        if let problem = job.problem(home: home) { throw problem }
        try write(job, to: directory.appendingPathComponent(Self.fileName(job.id)))
        return job
    }

    func delete(id: String) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.fileName(id)))
    }

    /// Id livre a partir do nome ("renders", "renders-2"…).
    func freeID(for name: String) -> String {
        let base = CleaningJob.makeID(from: name)
        let taken = Set(jobs().map(\.id) + pendingProposals().map(\.id))
        var candidate = base
        var counter = 2
        while taken.contains(candidate) {
            candidate = "\(base)-\(counter)"
            counter += 1
        }
        return candidate
    }

    // MARK: - Propostas de agentes

    func pendingProposals() -> [CleaningJob] {
        load(CleaningJob.self, in: proposals).sorted { ($0.origin.created ?? .distantPast) > ($1.origin.created ?? .distantPast) }
    }

    /// Guarda a proposta de um agente. Nada roda: vira job só quando aprovada.
    func propose(_ job: CleaningJob, client: String?, reason: String?) throws -> CleaningJob {
        var proposal = job
        if proposal.id.isEmpty { proposal.id = freeID(for: proposal.name) }
        proposal.id = CleaningJob.makeID(from: proposal.id)
        // Um agente não se dá permissão de rodar sem perguntar.
        proposal.access.agentsRunWithoutAsking = false
        proposal.origin = .init(by: "agent", client: client, reason: reason, created: Date())
        if let problem = proposal.problem(home: home) { throw problem }
        try write(proposal, to: proposals.appendingPathComponent(Self.fileName(proposal.id)))
        return proposal
    }

    func approve(_ proposal: CleaningJob, allowAgentsToRun: Bool = false) throws {
        var job = proposal
        job.access.agentsRunWithoutAsking = allowAgentsToRun
        try save(job)
        reject(id: proposal.id)
    }

    func reject(id: String) {
        try? FileManager.default.removeItem(at: proposals.appendingPathComponent(Self.fileName(id)))
    }

    // MARK: - Pedidos de execução (MCP → popover)

    struct RunRequest: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let jobID: String
        let client: String?
        let created: Date

        /// Sem resposta em 10 minutos, o pedido expira.
        var isExpired: Bool { Date().timeIntervalSince(created) > JobStore.requestLifetime }
    }

    struct RunResponse: Codable, Equatable, Sendable {
        /// `ran` ou `declined`.
        let status: String
        let freedBytes: Int64
        let items: Int
        let errors: [String]
        let finished: Date
    }

    static let requestLifetime: TimeInterval = 600

    func request(jobID: String, client: String?) throws -> RunRequest {
        let request = RunRequest(id: UUID().uuidString, jobID: jobID, client: client, created: Date())
        try write(request, to: requests.appendingPathComponent("\(request.id).json"))
        return request
    }

    /// Pedidos válidos; os vencidos são apagados aqui.
    func pendingRequests() -> [RunRequest] {
        let all = load(RunRequest.self, in: requests)
        for expired in all where expired.isExpired { finish(expired.id) }
        return all.filter { !$0.isExpired }.sorted { $0.created < $1.created }
    }

    func respond(to request: RunRequest, with response: RunResponse) {
        try? write(response, to: results.appendingPathComponent("\(request.id).json"))
        finish(request.id)
    }

    func response(for requestID: String) -> RunResponse? {
        let url = results.appendingPathComponent("\(requestID).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        try? FileManager.default.removeItem(at: url)
        return try? Self.decoder.decode(RunResponse.self, from: data)
    }

    private func finish(_ requestID: String) {
        try? FileManager.default.removeItem(at: requests.appendingPathComponent("\(requestID).json"))
    }

    // MARK: - Histórico

    struct Run: Codable, Equatable, Sendable {
        let finished: Date
        /// `you`, `schedule`, `agent:<cliente>`.
        let by: String
        let freedBytes: Int64
        let items: Int
        let errors: [String]
    }

    static let historyLimit = 50

    func runs(of jobID: String) -> [Run] {
        let url = history.appendingPathComponent(Self.fileName(jobID))
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? Self.decoder.decode([Run].self, from: data)) ?? []
    }

    func record(_ result: CleaningResult, jobID: String, by: String) {
        let run = Run(finished: Date(), by: by, freedBytes: result.bytesRemoved, items: result.filesRemoved,
                      errors: result.errors)
        let runs = Array(([run] + runs(of: jobID)).prefix(Self.historyLimit))
        try? write(runs, to: history.appendingPathComponent(Self.fileName(jobID)))
    }

    // MARK: - Jobs prontos e migração

    static let migrationKey = "jobs.migratedNicheCategories"

    /// As categorias de nicho antigas viraram jobs prontos. Quem tinha algo
    /// delas no Mac recebe o job ativo, com o nome antigo como apelido; quem
    /// não tinha só o vê na galeria.
    func installMigratedTemplates(defaults: UserDefaults = .standard, home: String = NSHomeDirectory()) {
        guard !defaults.bool(forKey: Self.migrationKey) else { return }
        let runner = JobRunner(home: home)
        let existing = Set(jobs().map(\.id))
        for template in JobTemplates.all where template.migratedCategory != nil && !existing.contains(template.job.id) {
            let found = template.job.locations.contains { !runner.expand(CleaningJob.expand($0.path, home: home)).isEmpty }
            if found { _ = try? save(template.job) }
        }
        defaults.set(true, forKey: Self.migrationKey)
    }

    // MARK: - Arquivos

    static func fileName(_ id: String) -> String {
        "\(CleaningJob.makeID(from: id)).json"
    }

    private func load<T: Decodable>(_ type: T.Type, in folder: URL) -> [T] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            do {
                return try Self.decoder.decode(T.self, from: data)
            } catch {
                Logger.shared.log("Job inválido em \(url.lastPathComponent): \(error)", level: .warning)
                return nil
            }
        }
    }

    private func write(_ value: some Encodable, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder.encode(value).write(to: url, options: .atomic)
    }
}

extension CleaningJob.Problem: LocalizedError {
    var errorDescription: String? { message }
}
