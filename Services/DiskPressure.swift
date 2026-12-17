// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation
import UserNotifications

/// Quão apertado está o disco. Um só critério para o app (notificação), para o
/// servidor MCP (`disk_status`) e para o aviso que entra na conversa do Claude
/// Code (`MAC-LIMPO --disk-status --hook=…`).
///
/// Limites fixos em GB, não em porcentagem: um build de Xcode, Rust ou Gradle
/// pede o mesmo espaço num disco de 256 GB ou de 2 TB.
struct DiskPressure: Equatable {
    enum Level: String, Comparable {
        case ok
        case low
        case critical

        private var rank: Int {
            switch self {
            case .ok: 0
            case .low: 1
            case .critical: 2
            }
        }

        static func < (lhs: Level, rhs: Level) -> Bool {
            lhs.rank < rhs.rank
        }
    }

    static let criticalBelow: Int64 = 15 * 1_000_000_000
    static let lowBelow: Int64 = 40 * 1_000_000_000

    let free: Int64
    let total: Int64

    var level: Level {
        Self.level(free: free)
    }

    static func level(free: Int64) -> Level {
        if free < criticalBelow { return .critical }
        if free < lowBelow { return .low }
        return .ok
    }

    static func current() -> DiskPressure {
        let helper = FileSystemHelper.shared
        return DiskPressure(free: helper.availableDiskSpace(), total: helper.totalDiskSpace())
    }

    var freeText: String {
        FileSystemHelper.shared.formatBytes(free)
    }

    var totalText: String {
        FileSystemHelper.shared.formatBytes(total)
    }

    var payload: [String: Any] {
        [
            "free_bytes": free,
            "free": freeText,
            "total_bytes": total,
            "total": totalText,
            "used_percent": total > 0 ? Int((Double(total - free) / Double(total) * 100).rounded()) : 0,
            "level": level.rawValue,
            "thresholds": ["critical_below_bytes": Self.criticalBelow, "low_below_bytes": Self.lowBelow],
            "advice": advice
        ]
    }

    /// O que o agente deve fazer agora, em inglês (lido pelo modelo, não pelo usuário).
    var advice: String {
        switch level {
        case .ok:
            "Disk space is fine. No action needed."
        case .low:
            """
            Disk space is getting low. Before large builds, installs or downloads, offer the user a cleanup: \
            call dev_environment or scan (group Development), show what can be freed and clean only what they approve.
            """
        case .critical:
            """
            Disk space is critical: builds, installs and even saving files may fail (ENOSPC). Tell the user now. \
            Call project_artifacts for the current project and dev_environment, propose the largest safe items \
            (caches and build output, which are regenerable), and clean what they approve with clean_project / clean.
            """
        }
    }

    // MARK: - Aviso para o Claude Code

    enum HookEvent: String {
        /// Início de sessão: avisa com o disco baixo ou crítico.
        case session
        /// Cada mensagem do usuário: só com o disco crítico, e no máximo a cada
        /// `promptInterval`, para não repetir o aviso em toda mensagem.
        case prompt
    }

    static let promptInterval: TimeInterval = 30 * 60

    /// Texto que o hook põe no contexto do Claude, ou nil quando não há o que
    /// avisar. `lastWarning` é quando o último aviso de mensagem saiu.
    func hookContext(for event: HookEvent, lastWarning: Date?, now: Date = Date()) -> String? {
        switch event {
        case .session:
            guard level >= .low else { return nil }
        case .prompt:
            guard level == .critical else { return nil }
            if let lastWarning, now.timeIntervalSince(lastWarning) < Self.promptInterval { return nil }
        }
        let headline = level == .critical
            ? "⚠️ MAC-LIMPO: disk space is CRITICAL on this Mac — \(freeText) free of \(totalText)."
            : "MAC-LIMPO: disk space is low on this Mac — \(freeText) free of \(totalText)."
        return headline + " " + advice
            + " The mac-limpo MCP server provides disk_status, dev_environment, scan, project_artifacts, clean_project and clean."
            + " If those tools aren't available, tell the user to open MAC-LIMPO from the menu bar (Settings → AI agents)."
    }

    /// Modo `MAC-LIMPO --disk-status [--hook=session|prompt]`. Sem `--hook`,
    /// imprime o estado em JSON. Com `--hook`, imprime só o aviso (ou nada),
    /// que o Claude Code acrescenta ao contexto da conversa.
    static func runCommandAndExit(arguments: [String]) -> Never {
        let pressure = current()
        let hook = arguments.first { $0.hasPrefix("--hook=") }.flatMap { HookEvent(rawValue: String($0.dropFirst(7))) }
        guard let hook else {
            let data = (try? JSONSerialization.data(
                withJSONObject: pressure.payload,
                options: [.prettyPrinted, .sortedKeys]
            )) ?? Data()
            FileHandle.standardOutput.write(data + Data("\n".utf8))
            exit(0)
        }
        let stamp = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Caches/MAC-LIMPO/claude-disk-warning")
        let last = (try? FileManager.default.attributesOfItem(atPath: stamp.path))?[.modificationDate] as? Date
        if let text = pressure.hookContext(for: hook, lastWarning: hook == .prompt ? last : nil) {
            FileHandle.standardOutput.write(Data((text + "\n").utf8))
            try? FileManager.default.createDirectory(
                at: stamp.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? Data().write(to: stamp)
        }
        exit(0)
    }
}

/// Os hooks do Claude Code que levam o aviso de disco para a conversa, em
/// `~/.claude/settings.json`. Só as entradas do MAC-LIMPO (as que chamam
/// `--disk-status`) são tocadas; os outros hooks ficam como estão.
enum ClaudeHooks {
    static let marker = "--disk-status"

    static func settingsPath(home: String = NSHomeDirectory()) -> String {
        "\(home)/.claude/settings.json"
    }

    static func command(executable: String, event: DiskPressure.HookEvent) -> String {
        "'\(executable.replacingOccurrences(of: "'", with: "'\\''"))' \(marker) --hook=\(event.rawValue)"
    }

    private static let events: [(name: String, event: DiskPressure.HookEvent)] = [
        ("SessionStart", .session),
        ("UserPromptSubmit", .prompt)
    ]

    static func isInstalled(settings: Data?) -> Bool {
        guard let settings,
              let json = try? JSONSerialization.jsonObject(with: settings) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any]
        else { return false }
        return events.allSatisfy { name, _ in
            (hooks[name] as? [[String: Any]] ?? []).contains(where: isOurs)
        }
    }

    private static func isOurs(_ group: [String: Any]) -> Bool {
        (group["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String)?.contains(marker) == true }
    }

    /// `settings` com os dois hooks do MAC-LIMPO (trocando versões antigas).
    static func installing(settings: Data?, executable: String) throws -> Data {
        var json = try parse(settings)
        var hooks = json["hooks"] as? [String: Any] ?? [:]
        for (name, event) in events {
            var groups = (hooks[name] as? [[String: Any]] ?? []).filter { !isOurs($0) }
            groups.append([
                "hooks": [["type": "command", "command": command(executable: executable, event: event), "timeout": 10]]
            ])
            hooks[name] = groups
        }
        json["hooks"] = hooks
        return try serialize(json)
    }

    static func removing(settings: Data) throws -> Data {
        var json = try parse(settings)
        guard var hooks = json["hooks"] as? [String: Any] else { return settings }
        for (name, _) in events {
            guard let groups = hooks[name] as? [[String: Any]] else { continue }
            let kept = groups.filter { !isOurs($0) }
            hooks[name] = kept.isEmpty ? nil : kept
        }
        json["hooks"] = hooks
        return try serialize(json)
    }

    private static func parse(_ settings: Data?) throws -> [String: Any] {
        guard let settings, !settings.allSatisfy({ [0x20, 0x0A, 0x0D, 0x09].contains($0) }) else { return [:] }
        guard let json = try? JSONSerialization.jsonObject(with: settings) as? [String: Any] else {
            throw AgentConfig.ConfigError.unreadable(settingsPath())
        }
        return json
    }

    private static func serialize(_ json: [String: Any]) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: json,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }
}

/// Vigia o disco com o app aberto: quando ele fica crítico, uma notificação
/// avisa e lembra que dá para pedir ao Claude. Confere a cada 5 minutos — um
/// build enche o disco bem mais rápido que a medição de hora em hora do popover
/// — e avisa no máximo a cada 6 horas.
@MainActor
final class DiskPressureMonitor {
    static let shared = DiskPressureMonitor()
    static let checkInterval: TimeInterval = 5 * 60
    nonisolated static let notifyInterval: TimeInterval = 6 * 3600
    private static let lastNotifiedKey = "diskPressureLastNotified"

    private var timer: Timer?
    private(set) var lastLevel: DiskPressure.Level = .ok

    func start() {
        guard timer == nil else { return }
        check()
        let timer = Timer(timeInterval: Self.checkInterval, repeats: true) { _ in
            Task { @MainActor in DiskPressureMonitor.shared.check() }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func check() {
        let pressure = DiskPressure.current()
        defer { lastLevel = pressure.level }
        guard Self.shouldNotify(
            level: pressure.level,
            previous: lastLevel,
            lastNotified: UserDefaults.standard.object(forKey: Self.lastNotifiedKey) as? Date
        ) else { return }
        UserDefaults.standard.set(Date(), forKey: Self.lastNotifiedKey)
        notify(pressure)
    }

    /// Avisa ao entrar no crítico (se o último aviso tem mais de 15 min, para
    /// não piscar quando o disco oscila no limite) e, parado no crítico, de novo
    /// só depois de `notifyInterval`.
    nonisolated static func shouldNotify(
        level: DiskPressure.Level,
        previous: DiskPressure.Level,
        lastNotified: Date?,
        now: Date = Date()
    ) -> Bool {
        guard level == .critical else { return false }
        guard let lastNotified else { return true }
        let elapsed = now.timeIntervalSince(lastNotified)
        if previous != .critical { return elapsed >= 15 * 60 }
        return elapsed >= notifyInterval
    }

    private func notify(_ pressure: DiskPressure) {
        let connected = AgentConnector.shared.hasAnyConnection
        let title = String(localized: "Disk almost full — \(pressure.freeText) free")
        let body = connected
            ? String(localized: "Open MAC-LIMPO to free space, or ask Claude: it can talk to MAC-LIMPO.")
            : String(localized: "Open MAC-LIMPO to free space. In Settings → AI agents, connect Claude so it can help.")
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "disk-critical", content: content, trigger: nil))
        }
    }
}
