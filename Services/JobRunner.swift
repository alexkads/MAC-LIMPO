// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import AppKit
import Foundation

/// O que um job acharia agora, sem apagar nada.
struct JobPreview: Sendable, Equatable {
    struct Item: Sendable, Equatable {
        let path: String
        let size: Int64
    }

    struct Kept: Sendable, Equatable {
        let path: String
        let reason: String
    }

    let jobID: String
    var items: [Item] = []
    var kept: [Kept] = []
    /// O job não roda agora (app aberto, problema de configuração).
    var blocked: String?

    var total: Int64 { items.reduce(0) { $0 + $1.size } }
}

/// Mede e roda jobs. Usado pelo popover (categoria "Seus jobs" e telas de
/// jobs) e pelo servidor MCP, que é outro processo.
struct JobRunner: Sendable {
    let home: String
    /// Produção manda para o Lixo; os testes apagam direto no temporário.
    let useTrash: Bool
    /// Bundle ids abertos agora (injetável nos testes).
    let runningApps: @Sendable () -> Set<String>

    init(home: String = NSHomeDirectory(), useTrash: Bool = true,
         runningApps: @escaping @Sendable () -> Set<String> = JobRunner.currentRunningApps) {
        self.home = home
        self.useTrash = useTrash
        self.runningApps = runningApps
    }

    static let currentRunningApps: @Sendable () -> Set<String> = {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    private var fm: FileManager { .default }

    // MARK: - Prévia

    func preview(_ job: CleaningJob, measure: Bool = true) async -> JobPreview {
        var preview = JobPreview(jobID: job.id)
        if let problem = job.problem(home: home) {
            preview.blocked = problem.message
            return preview
        }
        let open = runningApps()
        if let app = job.rules.skipIfAppRunning.first(where: open.contains) {
            preview.blocked = String(localized: "Skipped while \(app) is open.")
            return preview
        }
        let (paths, kept) = candidates(job)
        preview.kept = kept
        guard measure else {
            preview.items = paths.map { .init(path: $0, size: 0) }
            return preview
        }
        let sizes = await FileSystemHelper.shared.sizesOfDirectoriesAsync(atPaths: paths)
        for path in paths {
            let size = sizes[path] ?? 0
            if let minimum = job.rules.minSize, size < minimum {
                preview.kept.append(.init(path: path, reason: String(localized: "smaller than the minimum size")))
                continue
            }
            preview.items.append(.init(path: path, size: size))
        }
        preview.items.sort { $0.size > $1.size }
        return preview
    }

    /// Itens que as regras deixam sair, e os que ficam com o motivo. Não mede.
    func candidates(_ job: CleaningJob) -> (paths: [String], kept: [JobPreview.Kept]) {
        var paths: [String] = []
        var kept: [JobPreview.Kept] = []
        for location in job.locations {
            var found = expand(CleaningJob.expand(location.path, home: home)).flatMap { items(in: $0, location) }
            if let sibling = job.rules.requiresSibling, !sibling.isEmpty {
                found = found.filter { path in
                    let parent = (path as NSString).deletingLastPathComponent
                    let ok = fm.fileExists(atPath: (parent as NSString).appendingPathComponent(sibling))
                    if !ok { kept.append(.init(path: path, reason: String(localized: "no \(sibling) next to it"))) }
                    return ok
                }
            }
            if let keep = job.rules.keepNewest, keep > 0 {
                // Também nunca sai o alvo de um link ao lado (`current -> releases/2.1`).
                let linked = found.reduce(into: Set<String>()) { set, path in
                    set.formUnion(PathBasedCleaningService.linkTargets(near: (path as NSString).deletingLastPathComponent))
                }
                let newest = Set(found.sorted { lastChange($0) > lastChange($1) }.prefix(keep))
                found = found.filter { path in
                    if newest.contains(path) {
                        kept.append(.init(path: path, reason: String(localized: "one of the newest")))
                        return false
                    }
                    if linked.contains(URL(fileURLWithPath: path).resolvingSymlinksInPath().path) {
                        kept.append(.init(path: path, reason: String(localized: "in use (linked)")))
                        return false
                    }
                    return true
                }
            }
            if let days = job.rules.olderThanDays, days > 0 {
                let limit = Date().addingTimeInterval(-Double(days) * 86400)
                found = found.filter { path in
                    let old = lastChange(path) < limit
                    if !old { kept.append(.init(path: path, reason: String(localized: "changed in the last \(days) days"))) }
                    return old
                }
            }
            paths += found
        }
        // Um item dentro de outro já listado sairia junto.
        var unique: [String] = []
        for path in Set(paths).sorted(by: { $0.count < $1.count })
            where !unique.contains(where: { ScanResult.containsPath(path, in: $0) }) {
            unique.append(path)
        }
        return (unique.sorted(), kept)
    }

    /// `*` resolvido componente a componente; sem curinga, o próprio caminho.
    func expand(_ path: String) -> [String] {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard standardized.contains("*") else { return exists(standardized) ? [standardized] : [] }
        var paths = ["/"]
        for component in standardized.split(separator: "/").map(String.init) {
            if component.contains("*") {
                paths = paths.flatMap { parent in
                    children(of: parent).filter { fnmatch(component, ($0 as NSString).lastPathComponent, 0) == 0 }
                }
            } else {
                paths = paths.map { ($0 as NSString).appendingPathComponent(component) }
            }
        }
        return paths.filter(exists).sorted()
    }

    private func items(in root: String, _ location: CleaningJob.Location) -> [String] {
        func matches(_ path: String) -> Bool {
            location.match.isEmpty || location.match.contains {
                fnmatch($0.trimmingCharacters(in: .whitespaces), (path as NSString).lastPathComponent, FNM_CASEFOLD) == 0
            }
        }
        switch location.select {
        case .itself:
            return [root]
        case .children:
            return children(of: root).filter(matches)
        case .files:
            guard isDirectory(root) else { return matches(root) ? [root] : [] }
            if !location.recursive {
                return children(of: root).filter { !isDirectory($0) && matches($0) }
            }
            var files: [String] = []
            let walker = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                       options: [.skipsPackageDescendants])
            while let url = walker?.nextObject() as? URL {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true { walker?.skipDescendants(); continue }
                if values?.isDirectory != true, matches(url.path) { files.append(url.path) }
            }
            return files
        }
    }

    private func children(of folder: String) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).filter { $0 != ".DS_Store" }
            .map { (folder as NSString).appendingPathComponent($0) }
    }

    private func exists(_ path: String) -> Bool {
        (try? fm.attributesOfItem(atPath: path)) != nil
    }

    private func isDirectory(_ path: String) -> Bool {
        (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeDirectory
    }

    /// Última mudança: do item ou, numa pasta, do filho mais recente (uma
    /// pasta de testes muda de data só quando entra ou sai um filho direto).
    func lastChange(_ path: String) -> Date {
        func modified(_ candidate: String) -> Date {
            (try? fm.attributesOfItem(atPath: candidate))?[.modificationDate] as? Date ?? .distantPast
        }
        guard isDirectory(path) else { return modified(path) }
        return ([path] + children(of: path)).map(modified).max() ?? .distantPast
    }

    // MARK: - Execução

    /// Roda o job: refaz a prévia na hora e só tira o que continua batendo.
    func run(_ job: CleaningJob) async -> CleaningResult {
        let started = Date()
        let preview = await preview(job)
        if let blocked = preview.blocked {
            return CleaningResult(category: .customJobs, bytesRemoved: 0, filesRemoved: 0, errors: ["\(job.name): \(blocked)"],
                                  executionTime: 0, success: false)
        }
        var freed: Int64 = 0
        var removed = 0
        var errors: [String] = []
        switch job.removal {
        case .trash, .delete:
            for item in preview.items {
                if job.removal == .trash, useTrash, FileSystemHelper.shared.trashItem(atPath: item.path) {
                    freed += item.size
                    removed += 1
                    continue
                }
                if job.removal == .trash, useTrash {
                    // O Lixo recusou (outro volume, permissão): não apaga de vez sem o job pedir.
                    errors.append(String(localized: "Could not move \((item.path as NSString).lastPathComponent) to the Trash."))
                    continue
                }
                do {
                    try fm.removeItem(atPath: item.path)
                    freed += item.size
                    removed += 1
                } catch {
                    errors.append(String(localized: "Could not remove \((item.path as NSString).lastPathComponent)."))
                }
            }
        case .command:
            let arguments = (job.command ?? []).filter { !$0.isEmpty }
            let before = preview.total
            let result = await runBlocking {
                ShellExecutor.shared.run("/usr/bin/env", arguments, timeout: 600,
                                         workingDirectory: URL(fileURLWithPath: home))
            }
            if result.exitCode != 0 {
                errors.append(String(localized: "The command failed: \(result.error.trimmingCharacters(in: .whitespacesAndNewlines))"))
            }
            let after = await self.preview(job).total
            freed = max(0, before - after)
            removed = result.exitCode == 0 ? 1 : 0
        }
        Logger.shared.log("Job \(job.id): \(freed) bytes, \(removed) itens, \(errors.count) erros", level: .info)
        return CleaningResult(category: .customJobs, bytesRemoved: freed, filesRemoved: removed, errors: errors,
                              executionTime: Date().timeIntervalSince(started), success: errors.isEmpty)
    }
}
