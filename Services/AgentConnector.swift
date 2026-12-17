// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import AppKit
import Combine
import Foundation

/// Clientes MCP que o MAC-LIMPO sabe configurar.
enum AgentClient: String, CaseIterable, Identifiable {
    case claudeDesktop
    case claudeCode
    case cursor
    case vscode
    case windsurf

    var id: String {
        rawValue
    }

    /// Nomes de produto: iguais em todos os idiomas.
    var displayName: String {
        switch self {
        case .claudeDesktop: "Claude Desktop"
        case .claudeCode: "Claude Code"
        case .cursor: "Cursor"
        case .vscode: "VS Code"
        case .windsurf: "Windsurf"
        }
    }

    /// Arquivo JSON de configuração. O Claude Code guarda a dele no
    /// `~/.claude.json`, que muda o tempo todo: só é lido, e a escrita vai pela
    /// própria CLI (`claude mcp add`).
    func configPath(home: String = NSHomeDirectory()) -> String {
        switch self {
        case .claudeDesktop: "\(home)/Library/Application Support/Claude/claude_desktop_config.json"
        case .claudeCode: "\(home)/.claude.json"
        case .cursor: "\(home)/.cursor/mcp.json"
        case .vscode: "\(home)/Library/Application Support/Code/User/mcp.json"
        case .windsurf: "\(home)/.codeium/windsurf/mcp_config.json"
        }
    }

    /// Chave da lista de servidores no arquivo.
    var serversKey: String {
        self == .vscode ? "servers" : "mcpServers"
    }

    /// Pasta cuja existência mostra que o cliente está instalado.
    func installMarkers(home: String = NSHomeDirectory()) -> [String] {
        switch self {
        case .claudeDesktop: [
                "/Applications/Claude.app",
                "\(home)/Applications/Claude.app",
                "\(home)/Library/Application Support/Claude"
            ]
        case .claudeCode: ["\(home)/.claude"]
        case .cursor: ["/Applications/Cursor.app", "\(home)/.cursor"]
        case .vscode: ["/Applications/Visual Studio Code.app", "\(home)/Library/Application Support/Code/User"]
        case .windsurf: ["/Applications/Windsurf.app", "\(home)/.codeium/windsurf"]
        }
    }

    /// Entrada do servidor no formato do cliente.
    func entry(command: String) -> [String: Any] {
        var entry: [String: Any] = ["command": command, "args": [MCPServer.argument]]
        if self == .vscode { entry["type"] = "stdio" }
        return entry
    }
}

/// Lê e grava a configuração MCP dos clientes. As funções `static` não tocam em
/// disco nem em estado: são as que os testes exercitam.
enum AgentConfig {
    static let serverKey = MCPServer.serverName

    enum Status: Equatable {
        case notConnected
        case connected
        /// Aponta para outro executável (o app mudou de lugar ou foi um build de teste).
        case outdated(String)
    }

    enum ConfigError: LocalizedError {
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case let .unreadable(path):
                String(
                    localized: "\((path as NSString).lastPathComponent) isn't plain JSON (it may have comments). Use Copy Configuration and paste it in by hand."
                )
            }
        }
    }

    static func status(config: Data?, key: String, command: String) -> Status {
        guard let config,
              let json = try? JSONSerialization.jsonObject(with: config) as? [String: Any],
              let servers = json[key] as? [String: Any],
              let entry = servers[serverKey] as? [String: Any]
        else { return .notConnected }
        let current = entry["command"] as? String ?? ""
        return current == command ? .connected : .outdated(current)
    }

    /// `config` com o MAC-LIMPO em `key`, preservando tudo o mais (outros
    /// servidores, preferências do app). Recusa arquivo que não é JSON puro em
    /// vez de sobrescrever.
    static func merging(config: Data?, key: String, entry: [String: Any], path: String) throws -> Data {
        var json: [String: Any] = [:]
        if let config, !config.allSatisfy({ [0x20, 0x0A, 0x0D, 0x09].contains($0) }) {
            guard let parsed = try? JSONSerialization.jsonObject(with: config) as? [String: Any] else {
                throw ConfigError.unreadable(path)
            }
            json = parsed
        }
        var servers = json[key] as? [String: Any] ?? [:]
        servers[serverKey] = entry
        json[key] = servers
        return try JSONSerialization.data(
            withJSONObject: json,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    static func removing(config: Data, key: String, path: String) throws -> Data {
        guard var json = try? JSONSerialization.jsonObject(with: config) as? [String: Any] else {
            throw ConfigError.unreadable(path)
        }
        var servers = json[key] as? [String: Any] ?? [:]
        servers.removeValue(forKey: serverKey)
        json[key] = servers
        return try JSONSerialization.data(
            withJSONObject: json,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    /// Trecho para colar à mão em qualquer cliente MCP.
    static func snippet(command: String) -> String {
        let json: [String: Any] = ["mcpServers": [serverKey: AgentClient.cursor.entry(command: command)]]
        let data = (try? JSONSerialization.data(
            withJSONObject: json,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// A CLI do Claude Code: no PATH do app, nos lugares de instalação conhecidos
    /// ou na versão mais nova do nvm.
    static func claudeCLI(home: String = NSHomeDirectory()) -> String? {
        let candidates = ["\(home)/.local/bin", "\(home)/.claude/local"] + DevEcosystem.searchDirectories(home: home)
        return DevEcosystem.locate("claude", in: candidates)
    }
}

/// Estado dos clientes para a seção "AI agents" dos Ajustes.
@MainActor
final class AgentConnector: ObservableObject {
    static let shared = AgentConnector()

    @Published private(set) var statuses: [AgentClient: AgentConfig.Status] = [:]
    @Published private(set) var installed: [AgentClient] = []
    @Published private(set) var busy: Set<AgentClient> = []
    /// Hooks do aviso de disco no `~/.claude/settings.json`.
    @Published private(set) var claudeHooksInstalled = false
    @Published var message: String?

    /// O executável que o cliente vai abrir com `--mcp`.
    let command = Bundle.main.executablePath ?? "/Applications/MAC-LIMPO.app/Contents/MacOS/MAC-LIMPO"

    private init() {}

    /// Algum cliente já conectado (para a notificação de disco cheio sugerir o Claude).
    var hasAnyConnection: Bool {
        statuses.values.contains(.connected)
    }

    func refresh() {
        let fm = FileManager.default
        installed = AgentClient.allCases.filter { client in
            if client == .claudeCode, AgentConfig.claudeCLI() == nil { return false }
            return client.installMarkers().contains { fm.fileExists(atPath: $0) }
        }
        for client in AgentClient.allCases {
            let data = fm.contents(atPath: client.configPath())
            statuses[client] = AgentConfig.status(config: data, key: client.serversKey, command: command)
        }
        claudeHooksInstalled = ClaudeHooks.isInstalled(settings: fm.contents(atPath: ClaudeHooks.settingsPath()))
    }

    func connect(_ client: AgentClient) {
        let success = client == .claudeCode
            ?
            String(
                localized: "MAC-LIMPO added to Claude Code. New sessions get the tools, and Claude is warned when the disk runs low."
            )
            : String(localized: "MAC-LIMPO added to \(client.displayName). Restart it to load the tools.")
        run(client, success: success) { command in
            if client == .claudeCode {
                try Self.claudeCode(["mcp", "remove", "--scope", "user", AgentConfig.serverKey], allowFailure: true)
                try Self.claudeCode([
                    "mcp",
                    "add",
                    "--scope",
                    "user",
                    AgentConfig.serverKey,
                    "--",
                    command,
                    MCPServer.argument
                ])
                // O aviso de disco baixo entra na conversa por hooks: é assim que
                // o Claude puxa o assunto sozinho quando o espaço acaba.
                let path = ClaudeHooks.settingsPath()
                let current = FileManager.default.contents(atPath: path)
                try Self.write(
                    ClaudeHooks.installing(settings: current, executable: command),
                    to: path,
                    original: current
                )
                return
            }
            let path = client.configPath()
            let current = FileManager.default.contents(atPath: path)
            let updated = try AgentConfig.merging(
                config: current,
                key: client.serversKey,
                entry: client.entry(command: command),
                path: path
            )
            try Self.write(updated, to: path, original: current)
        }
    }

    /// Grava de forma atômica, guardando antes uma cópia do original (uma vez).
    private nonisolated static func write(_ data: Data, to path: String, original: Data?) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = path + ".mac-limpo-backup"
        if let original, !FileManager.default.fileExists(atPath: backup) {
            try? original.write(to: URL(fileURLWithPath: backup))
        }
        try data.write(to: url, options: .atomic)
    }

    func disconnect(_ client: AgentClient) {
        run(client, success: String(localized: "MAC-LIMPO removed from \(client.displayName).")) { _ in
            if client == .claudeCode {
                try Self.claudeCode(["mcp", "remove", "--scope", "user", AgentConfig.serverKey], allowFailure: true)
                let path = ClaudeHooks.settingsPath()
                if let current = FileManager.default.contents(atPath: path) {
                    try Self.write(ClaudeHooks.removing(settings: current), to: path, original: current)
                }
                return
            }
            let path = client.configPath()
            guard let current = FileManager.default.contents(atPath: path) else { return }
            let updated = try AgentConfig.removing(config: current, key: client.serversKey, path: path)
            try updated.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    func copyConfiguration() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(AgentConfig.snippet(command: command), forType: .string)
        message = String(localized: "Configuration copied. Paste it into your MCP client's settings.")
    }

    private func run(_ client: AgentClient, success: String, _ work: @escaping @Sendable (String) throws -> Void) {
        busy.insert(client)
        message = nil
        let command = command
        Task.detached {
            let failure: String?
            do {
                try work(command)
                failure = nil
            } catch {
                failure = error.localizedDescription
            }
            await MainActor.run {
                self.busy.remove(client)
                self.message = failure ?? success
                self.refresh()
            }
        }
    }

    struct CLIError: LocalizedError {
        let errorDescription: String?
    }

    /// Roda a CLI do Claude Code com o diretório dela no PATH (instalada pelo
    /// npm, é um script `#!/usr/bin/env node`).
    private nonisolated static func claudeCode(_ arguments: [String], allowFailure: Bool = false) throws {
        guard let cli = AgentConfig.claudeCLI() else {
            throw CLIError(errorDescription: String(localized: "The claude command wasn't found."))
        }
        let path = ([(cli as NSString).deletingLastPathComponent] + DevEcosystem.searchDirectories() + ["/bin"])
            .joined(separator: ":")
        let result = ShellExecutor.shared.run(cli, arguments, timeout: 60, environment: ["PATH": path])
        if result.exitCode != 0, !allowFailure {
            let detail = result.error.isEmpty ? result.output : result.error
            throw CLIError(errorDescription: detail.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
