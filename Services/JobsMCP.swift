// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Ferramentas MCP dos jobs. O agente lista, prevê e propõe; quem decide é a
/// pessoa, no popover:
/// - `job_propose` vira proposta, que só vira job quando aprovada;
/// - `job_run` roda direto só se o job libera agentes; senão deixa um pedido
///   que o popover mostra e espera a resposta (até 10 minutos).
struct JobsMCP: Sendable {
    let store: JobStore
    let runner: JobRunner
    /// Nome do cliente MCP (`clientInfo.name` do `initialize`).
    let client: String?
    /// Quanto `job_run` espera pela resposta da pessoa antes de devolver "pending".
    let defaultWait: TimeInterval

    init(store: JobStore = JobStore(), runner: JobRunner = JobRunner(), client: String? = nil,
         defaultWait: TimeInterval = 40) {
        self.store = store
        self.runner = runner
        self.client = client
        self.defaultWait = defaultWait
    }

    static let names: Set<String> = ["jobs_list", "templates_list", "job_preview", "job_propose", "job_run", "job_history"]

    static var tools: [[String: Any]] {
        let jobArgument: [String: Any] = ["type": "string", "description": "Job id, name or alias (old category name)."]
        let readOnly: [String: Any] = ["readOnlyHint": true, "openWorldHint": false]
        return [
            [
                "name": "jobs_list",
                "title": "List cleanup jobs",
                "description": """
                Lists the user's cleanup jobs: cleanups specific to this Mac (an app's cache, a project's renders, a tool's \
                leftovers), with where they look, their rules, how items go (trash, delete, command), whether agents may \
                run them without asking, and aliases (old category names). Instant.
                """,
                "inputSchema": ["type": "object", "properties": [String: Any]()],
                "annotations": readOnly
            ],
            [
                "name": "templates_list",
                "title": "List ready-made jobs",
                "description": "Ready-made jobs that ship with MAC-LIMPO, whether each one finds anything on this Mac, and whether it is already active.",
                "inputSchema": ["type": "object", "properties": [String: Any]()],
                "annotations": readOnly
            ],
            [
                "name": "job_preview",
                "title": "Preview a job",
                "description": "Measures what a job would remove right now, and what stays and why, without deleting anything. Pass job (an existing one) or definition (a draft to try before proposing).",
                "inputSchema": [
                    "type": "object",
                    "properties": ["job": jobArgument, "definition": definitionSchema]
                ],
                "annotations": readOnly
            ],
            [
                "name": "job_propose",
                "title": "Propose a job",
                "description": """
                Proposes a new cleanup job (or a change to one, same id). It does NOT run and does not become a job: it shows \
                up in the MAC-LIMPO menu for the user to approve, edit or decline. Paths must be inside the home folder; the \
                home itself, ~/Library, system and personal folders without filters are refused. Prefer removal "trash". \
                Use job_preview with the same definition first.
                """,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "definition": definitionSchema,
                        "reason": ["type": "string", "description": "Why this cleanup is safe and useful, shown to the user as your words."]
                    ],
                    "required": ["definition", "reason"]
                ],
                "annotations": ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false]
            ],
            [
                "name": "job_run",
                "title": "Run a job",
                "description": """
                Runs a job. Unless the user allowed agents to run this job without asking, MAC-LIMPO asks the user in its \
                menu and this call waits for the answer (up to wait_seconds); if nobody answers in time it returns \
                status "pending" with a request_id to check later with job_history.
                """,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "job": jobArgument,
                        "wait_seconds": ["type": "integer", "description": "How long to wait for the user (0–300, default 40). Keep it under your client's request timeout."]
                    ],
                    "required": ["job"]
                ],
                "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false]
            ],
            [
                "name": "job_history",
                "title": "Job history",
                "description": "Recent runs of a job (when, who asked, freed space, errors), or the answer to a pending job_run request_id.",
                "inputSchema": [
                    "type": "object",
                    "properties": ["job": jobArgument, "request_id": ["type": "string"]]
                ],
                "annotations": readOnly
            ]
        ]
    }

    static var definitionSchema: [String: Any] { [
        "type": "object",
        "description": "A job: {name, where:[{path, select: self|children|files, match:[\"*.log\"], recursive}], rules:{olderThanDays, keepNewest, minSize, requiresSibling, skipIfAppRunning:[bundle ids]}, removal: trash|delete|command, command:[args]}",
        "properties": [
            "id": ["type": "string"],
            "name": ["type": "string"],
            "where": ["type": "array", "items": ["type": "object"]],
            "rules": ["type": "object"],
            "removal": ["type": "string", "enum": ["trash", "delete", "command"]],
            "command": ["type": "array", "items": ["type": "string"]]
        ],
        "required": ["name", "where"]
    ] }

    struct Failure: Error {
        let message: String
    }

    func call(_ tool: String, _ arguments: [String: Any]) async throws -> [String: Any] {
        switch tool {
        case "jobs_list":
            return ["jobs": store.jobs().map(describe), "pending_proposals": store.pendingProposals().map(\.id)]
        case "templates_list":
            let active = Set(store.jobs().map(\.id))
            var rows: [[String: Any]] = []
            for template in JobTemplates.all {
                let found = template.job.locations.contains { !runner.expand(CleaningJob.expand($0.path, home: runner.home)).isEmpty }
                rows.append(["id": template.job.id, "name": template.job.name, "summary": template.summary,
                             "group": template.group, "found_on_this_mac": found, "active": active.contains(template.job.id)])
            }
            return ["templates": rows]
        case "job_preview":
            let job = try resolve(arguments)
            if !job.access.agentsPreview, arguments["definition"] == nil {
                throw Failure(message: "The user doesn't let agents preview this job.")
            }
            return payload(await runner.preview(job), job: job)
        case "job_propose":
            guard let reason = arguments["reason"] as? String, !reason.isEmpty else {
                throw Failure(message: "reason is required: tell the user why this cleanup is safe.")
            }
            var job = try definition(arguments)
            if store.job(named: job.id) == nil, job.id.isEmpty || JobTemplates.template(id: job.id) == nil {
                job.id = job.id.isEmpty ? store.freeID(for: job.name) : job.id
            }
            do {
                let proposal = try store.propose(job, client: client, reason: reason)
                return ["status": "proposed", "id": proposal.id,
                        "note": "Waiting for the user to approve it in the MAC-LIMPO menu. Nothing runs until then."]
            } catch let problem as CleaningJob.Problem {
                throw Failure(message: problem.message)
            }
        case "job_run":
            return try await run(arguments)
        case "job_history":
            if let requestID = arguments["request_id"] as? String {
                if let response = store.response(for: requestID) { return answer(response) }
                let pending = store.pendingRequests().contains { $0.id == requestID }
                return ["status": pending ? "pending" : "unknown", "request_id": requestID]
            }
            let job = try resolve(arguments)
            return ["job": job.id, "runs": store.runs(of: job.id).map { run in
                ["finished": ISO8601DateFormatter().string(from: run.finished), "by": run.by,
                 "freed_bytes": run.freedBytes, "freed": FileSystemHelper.shared.formatBytes(run.freedBytes),
                 "items": run.items, "errors": run.errors] as [String: Any]
            }]
        default:
            throw Failure(message: "Unknown tool: \(tool)")
        }
    }

    private func run(_ arguments: [String: Any]) async throws -> [String: Any] {
        guard let name = arguments["job"] as? String, let job = store.job(named: name) else {
            throw Failure(message: "Unknown job. Call jobs_list for the ids, or job_propose to create one.")
        }
        if job.access.agentsRunWithoutAsking {
            await MCPServer.destructiveGate.acquire()
            let result = await runner.run(job)
            MCPServer.destructiveGate.release()
            store.record(result, jobID: job.id, by: "agent:\(client ?? "mcp")")
            MCPServer.announceCleaned([CleaningCategory.customJobs.rawValue])
            return ["status": "ran", "job": job.id, "freed_bytes": result.bytesRemoved,
                    "freed": FileSystemHelper.shared.formatBytes(result.bytesRemoved), "items": result.filesRemoved,
                    "errors": result.errors, "removal": job.removal.rawValue]
        }
        let request = try store.request(jobID: job.id, client: client)
        let wait = min(300, max(0, (arguments["wait_seconds"] as? Double) ?? (arguments["wait_seconds"] as? Int).map(Double.init) ?? defaultWait))
        let deadline = Date().addingTimeInterval(wait)
        while Date() < deadline {
            if let response = store.response(for: request.id) { return answer(response) }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if let response = store.response(for: request.id) { return answer(response) }
        return ["status": "pending", "request_id": request.id,
                "note": "The user hasn't answered in the MAC-LIMPO menu yet. Check later with job_history(request_id). The request expires in 10 minutes."]
    }

    private func answer(_ response: JobStore.RunResponse) -> [String: Any] {
        ["status": response.status, "freed_bytes": response.freedBytes,
         "freed": FileSystemHelper.shared.formatBytes(response.freedBytes), "items": response.items, "errors": response.errors]
    }

    /// Um job existente (`job`) ou um rascunho (`definition`).
    private func resolve(_ arguments: [String: Any]) throws -> CleaningJob {
        if arguments["definition"] != nil { return try definition(arguments) }
        guard let name = arguments["job"] as? String else { throw Failure(message: "Pass job or definition.") }
        guard let job = store.job(named: name) ?? JobTemplates.all.first(where: { $0.job.answers(to: name) })?.job else {
            throw Failure(message: "Unknown job: \(name). Call jobs_list.")
        }
        return job
    }

    private func definition(_ arguments: [String: Any]) throws -> CleaningJob {
        guard var object = arguments["definition"] as? [String: Any] else {
            throw Failure(message: "definition must be an object with name and where.")
        }
        if object["id"] == nil { object["id"] = "" }
        // Permissões e origem não vêm do agente.
        object.removeValue(forKey: "access")
        object.removeValue(forKey: "origin")
        do {
            let data = try JSONSerialization.data(withJSONObject: object)
            return try JobStore.decoder.decode(CleaningJob.self, from: data)
        } catch {
            throw Failure(message: "definition isn't a valid job: \(error.localizedDescription)")
        }
    }

    func describe(_ job: CleaningJob) -> [String: Any] {
        var info: [String: Any] = [
            "id": job.id, "name": job.name, "aliases": job.aliases,
            "where": job.locations.map { ["path": $0.path, "select": $0.select.rawValue, "match": $0.match, "recursive": $0.recursive] },
            "removal": job.removal.rawValue,
            "agents_can_run_without_asking": job.access.agentsRunWithoutAsking,
            "in_popover": job.access.popover,
            "origin": job.origin.by
        ]
        if let command = job.command { info["command"] = command }
        if let days = job.rules.olderThanDays { info["older_than_days"] = days }
        if let keep = job.rules.keepNewest { info["keep_newest"] = keep }
        return info
    }

    func payload(_ preview: JobPreview, job: CleaningJob) -> [String: Any] {
        var info: [String: Any] = [
            "job": job.id, "removal": job.removal.rawValue,
            "total_bytes": preview.total, "total": FileSystemHelper.shared.formatBytes(preview.total),
            "items": preview.items.prefix(50).map { ["path": $0.path, "size_bytes": $0.size] as [String: Any] },
            "kept": preview.kept.prefix(25).map { ["path": $0.path, "reason": $0.reason] }
        ]
        if preview.items.count > 50 { info["more_items"] = preview.items.count - 50 }
        if let blocked = preview.blocked { info["blocked"] = blocked }
        if let problem = job.problem(home: runner.home) { info["problem"] = problem.message }
        return info
    }
}

/// Valor protegido por trava, para estado global simples entre tarefas.
final class LockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}
