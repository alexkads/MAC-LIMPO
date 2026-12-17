// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import AppKit
import Combine
import SwiftUI
import UserNotifications

/// Estado dos jobs para o popover: os jobs, as propostas e os pedidos que os
/// agentes deixam pelo MCP (outro processo, só por arquivos), as prévias e o
/// agendamento. Vive enquanto o app está aberto, com o popover fechado também.
@MainActor
final class JobsModel: ObservableObject {
    static let shared = JobsModel()

    @Published private(set) var jobs: [CleaningJob] = []
    @Published private(set) var proposals: [CleaningJob] = []
    @Published private(set) var requests: [JobStore.RunRequest] = []
    @Published private(set) var previews: [String: JobPreview] = [:]
    @Published private(set) var running: Set<String> = []
    @Published var lastError: String?

    let store: JobStore
    private let runner: JobRunner
    private var timer: Timer?
    private var notified: Set<String> = []
    private var lastSchedulerCheck = Date.distantPast

    init(store: JobStore = JobStore(), runner: JobRunner = JobRunner()) {
        self.store = store
        self.runner = runner
    }

    /// Começa a vigiar a pasta dos jobs (a cada 3 s, só lista duas pastas).
    func start() {
        guard timer == nil else { return }
        store.installMigratedTemplates()
        reload()
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func reload() {
        jobs = store.jobs()
        proposals = store.pendingProposals()
        requests = store.pendingRequests()
    }

    private func tick() {
        let newProposals = store.pendingProposals()
        let newRequests = store.pendingRequests()
        if newProposals != proposals { proposals = newProposals }
        if newRequests != requests { requests = newRequests }
        for proposal in newProposals where notified.insert("p-\(proposal.id)").inserted {
            notify(title: String(localized: "A job was proposed"),
                   body: String(localized: "\(proposal.origin.client ?? "An agent") proposed “\(proposal.name)”. Nothing runs until you approve it."))
        }
        for request in newRequests where notified.insert("r-\(request.id)").inserted {
            let name = job(id: request.jobID)?.name ?? request.jobID
            notify(title: String(localized: "An agent wants to run a job"),
                   body: String(localized: "\(request.client ?? "An agent") asked to run “\(name)”. Review it in MAC-LIMPO."))
        }
        if Date().timeIntervalSince(lastSchedulerCheck) > 600 {
            lastSchedulerCheck = Date()
            runDueJobs()
        }
    }

    func job(id: String) -> CleaningJob? {
        jobs.first { $0.id == id }
    }

    // MARK: - Prévia

    func preview(_ job: CleaningJob) async -> JobPreview {
        let result = await runner.preview(job)
        previews[job.id] = result
        return result
    }

    func refreshPreviews() {
        let jobs = jobs
        Task {
            for job in jobs { _ = await preview(job) }
        }
    }

    // MARK: - Edição

    /// Salva; devolve a mensagem da recusa, se houver.
    @discardableResult
    func save(_ job: CleaningJob, replacing oldID: String? = nil) -> String? {
        do {
            try store.save(job)
            if let oldID, oldID != job.id { store.delete(id: oldID) }
            lastError = nil
            reload()
            return nil
        } catch let problem as CleaningJob.Problem {
            return problem.message
        } catch {
            return error.localizedDescription
        }
    }

    func delete(_ job: CleaningJob) {
        store.delete(id: job.id)
        previews[job.id] = nil
        reload()
    }

    func approve(_ proposal: CleaningJob, allowAgentsToRun: Bool) -> String? {
        do {
            try store.approve(proposal, allowAgentsToRun: allowAgentsToRun)
            reload()
            return nil
        } catch {
            return (error as? CleaningJob.Problem)?.message ?? error.localizedDescription
        }
    }

    func reject(_ proposal: CleaningJob) {
        store.reject(id: proposal.id)
        reload()
    }

    /// Ativa um job pronto (com id próprio se já houver um igual).
    func add(template: JobTemplates.Template) -> String? {
        var job = template.job
        if self.job(id: job.id) != nil { job.id = store.freeID(for: job.name) }
        return save(job)
    }

    func isActive(_ template: JobTemplates.Template) -> Bool {
        jobs.contains { $0.id == template.job.id }
    }

    func foundOnThisMac(_ template: JobTemplates.Template) -> Bool {
        template.job.locations.contains { !runner.expand(CleaningJob.expand($0.path, home: runner.home)).isEmpty }
    }

    // MARK: - Execução

    @discardableResult
    func run(_ job: CleaningJob, by: String = "you") async -> CleaningResult {
        running.insert(job.id)
        defer { running.remove(job.id) }
        let result = await runner.run(job)
        store.record(result, jobID: job.id, by: by)
        previews[job.id] = await runner.preview(job)
        return result
    }

    /// Resposta a um pedido de agente: roda (depois da Revisão da pessoa) ou recusa.
    func answer(_ request: JobStore.RunRequest, run shouldRun: Bool) async {
        guard shouldRun, let job = job(id: request.jobID) else {
            store.respond(to: request, with: .init(status: "declined", freedBytes: 0, items: 0, errors: [], finished: Date()))
            reload()
            return
        }
        let result = await run(job, by: "agent:\(request.client ?? "mcp")")
        store.respond(to: request, with: .init(status: "ran", freedBytes: result.bytesRemoved, items: result.filesRemoved,
                                               errors: result.errors, finished: Date()))
        reload()
    }

    // MARK: - Agendamento

    /// Jobs semanais cuja hora passou desde a última execução, e os de "pouco
    /// espaço" quando o disco está abaixo do limite (no máximo um por dia).
    func runDueJobs(now: Date = Date()) {
        let free = FileSystemHelper.shared.availableDiskSpace()
        for job in jobs where !job.schedule.isManual && !running.contains(job.id) {
            let last = store.runs(of: job.id).first?.finished ?? .distantPast
            if Self.isDue(job.schedule, lastRun: last, now: now, freeBytes: free) {
                Task { await run(job, by: "schedule") }
            }
        }
    }

    nonisolated static func isDue(_ schedule: CleaningJob.Schedule, lastRun: Date, now: Date, freeBytes: Int64,
                                  calendar: Calendar = .current) -> Bool {
        if let limit = schedule.lowSpaceGB, freeBytes < Int64(limit) * 1_000_000_000,
           now.timeIntervalSince(lastRun) > 86400 {
            return true
        }
        guard let weekly = schedule.weekly, let when = CleaningJob.parseWeekly(weekly) else { return false }
        var components = DateComponents()
        components.weekday = when.weekday
        components.hour = when.hour
        components.minute = when.minute
        // A última ocorrência do horário até agora.
        guard let next = calendar.nextDate(after: now.addingTimeInterval(-7 * 86400), matching: components,
                                           matchingPolicy: .nextTime),
              next <= now
        else { return false }
        var occurrence = next
        while let following = calendar.nextDate(after: occurrence, matching: components, matchingPolicy: .nextTime),
              following <= now {
            occurrence = following
        }
        return lastRun < occurrence
    }

    // MARK: - Arquivos

    func openFolder() {
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(store.directory)
    }

    func importJob() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        NSApp.activate()
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                guard let self else { return }
                do {
                    var job = try JobStore.decoder.decode(CleaningJob.self, from: Data(contentsOf: url))
                    job.origin = .init(by: "user", client: url.lastPathComponent, created: Date())
                    job.access.agentsRunWithoutAsking = false
                    if self.job(id: job.id) != nil { job.id = self.store.freeID(for: job.name) }
                    self.lastError = self.save(job)
                } catch {
                    self.lastError = String(localized: "That file isn't a MAC-LIMPO job.")
                }
            }
        }
    }

    func export(_ job: CleaningJob) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(job.id).json"
        panel.allowedContentTypes = [.json]
        NSApp.activate()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            try? JobStore.encoder.encode(job).write(to: url, options: .atomic)
        }
    }

    private func notify(title: String, body: String) {
        // Sem bundle (`swift run`) a central de notificações derruba o app.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
