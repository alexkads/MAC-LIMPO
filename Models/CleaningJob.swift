// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Um job de limpeza: uma limpeza que só faz sentido em alguns Macs (um app de
/// nicho, renders de um projeto, sobras de uma ferramenta), descrita por quem
/// usa — ou proposta por um agente pelo MCP — em vez de virar categoria fixa.
///
/// Fica num arquivo JSON em `~/Library/Application Support/MAC-LIMPO/jobs`,
/// lido pelo popover e pelo servidor MCP. O job só faz o que a
/// prévia mostra: onde procurar (`where`), o que pode sair (`rules`) e como sai
/// (`removal`).
struct CleaningJob: Codable, Equatable, Identifiable, Sendable {
    /// Onde procurar. `path` aceita `~` e `*` num componente (`~/Developer/*/test-results`).
    struct Location: Codable, Equatable, Sendable {
        enum Select: String, Codable, Sendable, CaseIterable {
            /// O próprio caminho (pasta ou arquivo) é o item.
            case itself = "self"
            /// Cada item dentro da pasta.
            case children
            /// Arquivos dentro da pasta (em subpastas com `recursive`).
            case files
        }

        var path: String
        var select: Select = .children
        /// Padrões de nome (`*.mov`); vazio = todos.
        var match: [String] = []
        var recursive: Bool = false

        init(path: String, select: Select = .children, match: [String] = [], recursive: Bool = false) {
            self.path = path
            self.select = select
            self.match = match
            self.recursive = recursive
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            path = try c.decode(String.self, forKey: .path)
            select = try c.decodeIfPresent(Select.self, forKey: .select) ?? .children
            match = try c.decodeIfPresent([String].self, forKey: .match) ?? []
            recursive = try c.decodeIfPresent(Bool.self, forKey: .recursive) ?? false
        }
    }

    struct Rules: Codable, Equatable, Sendable {
        /// Só itens sem mudança há mais de N dias.
        var olderThanDays: Int?
        /// Em cada local, os N itens mais novos ficam.
        var keepNewest: Int?
        /// Só itens maiores que isto (bytes).
        var minSize: Int64?
        /// Só se este arquivo existir ao lado do item (prova de que é saída de ferramenta).
        var requiresSibling: String?
        /// Não roda enquanto um destes apps (bundle id) estiver aberto.
        var skipIfAppRunning: [String] = []

        init(olderThanDays: Int? = nil, keepNewest: Int? = nil, minSize: Int64? = nil,
             requiresSibling: String? = nil, skipIfAppRunning: [String] = []) {
            self.olderThanDays = olderThanDays
            self.keepNewest = keepNewest
            self.minSize = minSize
            self.requiresSibling = requiresSibling
            self.skipIfAppRunning = skipIfAppRunning
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            olderThanDays = try c.decodeIfPresent(Int.self, forKey: .olderThanDays)
            keepNewest = try c.decodeIfPresent(Int.self, forKey: .keepNewest)
            minSize = try c.decodeIfPresent(Int64.self, forKey: .minSize)
            requiresSibling = try c.decodeIfPresent(String.self, forKey: .requiresSibling)
            skipIfAppRunning = try c.decodeIfPresent([String].self, forKey: .skipIfAppRunning) ?? []
        }
    }

    enum Removal: String, Codable, Sendable, CaseIterable {
        case trash, delete, command
    }

    struct Schedule: Codable, Equatable, Sendable {
        /// `"mon 09:00"`: dia da semana (sun…sat) e hora.
        var weekly: String?
        /// Roda quando o espaço livre fica abaixo disto (GB).
        var lowSpaceGB: Int?

        init(weekly: String? = nil, lowSpaceGB: Int? = nil) {
            self.weekly = weekly
            self.lowSpaceGB = lowSpaceGB
        }

        var isManual: Bool { weekly == nil && lowSpaceGB == nil }
    }

    struct Access: Codable, Equatable, Sendable {
        /// Entra na Revisão do popover (categoria "Seus jobs").
        var popover = true
        /// Agentes podem listar e prever pelo MCP.
        var agentsPreview = true
        /// Agentes podem rodar sem a confirmação no popover.
        var agentsRunWithoutAsking = false

        init(popover: Bool = true, agentsPreview: Bool = true, agentsRunWithoutAsking: Bool = false) {
            self.popover = popover
            self.agentsPreview = agentsPreview
            self.agentsRunWithoutAsking = agentsRunWithoutAsking
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            popover = try c.decodeIfPresent(Bool.self, forKey: .popover) ?? true
            agentsPreview = try c.decodeIfPresent(Bool.self, forKey: .agentsPreview) ?? true
            agentsRunWithoutAsking = try c.decodeIfPresent(Bool.self, forKey: .agentsRunWithoutAsking) ?? false
        }
    }

    struct Origin: Codable, Equatable, Sendable {
        /// `user`, `template` ou `agent`.
        var by: String
        /// Cliente MCP que propôs (`claude-code`), ou o id do job pronto.
        var client: String?
        /// Motivo dado pelo agente: texto dele, mostrado como tal.
        var reason: String?
        var created: Date?

        init(by: String, client: String? = nil, reason: String? = nil, created: Date? = nil) {
            self.by = by
            self.client = client
            self.reason = reason
            self.created = created
        }
    }

    var id: String
    var name: String
    /// Nomes antigos (categorias migradas): continuam valendo no MCP.
    var aliases: [String] = []
    var locations: [Location]
    var rules = Rules()
    var removal: Removal = .trash
    /// Com `removal == .command`: argumentos, sem shell (`["func", "extensions", "clean"]`).
    var command: [String]?
    var schedule = Schedule()
    var access = Access()
    var origin = Origin(by: "user")

    enum CodingKeys: String, CodingKey {
        case id, name, aliases, locations = "where", rules, removal, command, schedule, access, origin
    }

    init(id: String, name: String, aliases: [String] = [], locations: [Location], rules: Rules = Rules(),
         removal: Removal = .trash, command: [String]? = nil, schedule: Schedule = Schedule(),
         access: Access = Access(), origin: Origin = Origin(by: "user")) {
        self.id = id
        self.name = name
        self.aliases = aliases
        self.locations = locations
        self.rules = rules
        self.removal = removal
        self.command = command
        self.schedule = schedule
        self.access = access
        self.origin = origin
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        locations = try c.decode([Location].self, forKey: .locations)
        rules = try c.decodeIfPresent(Rules.self, forKey: .rules) ?? Rules()
        removal = try c.decodeIfPresent(Removal.self, forKey: .removal) ?? .trash
        command = try c.decodeIfPresent([String].self, forKey: .command)
        schedule = try c.decodeIfPresent(Schedule.self, forKey: .schedule) ?? Schedule()
        access = try c.decodeIfPresent(Access.self, forKey: .access) ?? Access()
        origin = try c.decodeIfPresent(Origin.self, forKey: .origin) ?? Origin(by: "user")
    }

    /// Responde por este nome? (id, nome ou apelido, sem diferenciar maiúsculas).
    func answers(to name: String) -> Bool {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        return ([id, self.name] + aliases).contains { $0.lowercased() == key }
    }

    /// Iniciais para o ícone ("Renders do projeto X" → "RP").
    var initials: String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).filter { $0.count > 2 || $0.first?.isUppercase == true }
        let letters = (words.isEmpty ? name.split(separator: " ") : words).prefix(2).compactMap(\.first)
        return String(letters).uppercased()
    }

    /// Id a partir do nome: minúsculas, sem acento, hífens.
    static func makeID(from name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        let slug = folded.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        return String(slug.prefix(60)).isEmpty ? "job" : String(slug.prefix(60))
    }

    // MARK: - Segurança

    /// Por que um job não pode ser salvo ou rodado.
    enum Problem: Error, Equatable, Sendable {
        case noName
        case noLocation
        case notInHome(String)
        case tooBroad(String)
        case protected(String)
        case wipesPersonalFolder(String)
        case noCommand
        case badSchedule

        var message: String {
            switch self {
            case .noName: String(localized: "Give the job a name.")
            case .noLocation: String(localized: "Add at least one place to look.")
            case let .notInHome(path): String(localized: "\(path) is outside your home folder.")
            case let .tooBroad(path):
                String(localized: "\(path) is too broad: choose the folder that holds what should go.")
            case let .protected(path):
                String(localized: "\(path) holds data apps and macOS need, so jobs can't touch it.")
            case let .wipesPersonalFolder(path):
                String(localized: "\(path) holds your files: add name patterns or an age rule so only what you mean goes.")
            case .noCommand: String(localized: "Type the command to run.")
            case .badSchedule: String(localized: "The schedule isn't valid.")
            }
        }
    }

    /// Pastas de dados que nenhum job toca (subárvore inteira).
    static let protectedSubtrees = [
        "Library/Keychains", "Library/Mail", "Library/Messages", "Library/Mobile Documents", "Library/Photos",
        "Library/Preferences", "Library/Accounts", "Library/Cookies", "Library/IdentityServices", "Library/Calendars",
        "Library/Group Containers", "Library/Containers", "Pictures/Photos Library.photoslibrary", ".ssh", ".gnupg"
    ]
    /// Pastas largas demais para serem o alvo direto (só subpastas delas).
    static let broadFolders = ["Library", "Library/Application Support", "Library/Caches", "Library/Logs",
                               ".config", ".local", ".local/share", ".cache"]
    /// Pastas pessoais: só com padrão de nome ou regra de idade, nunca inteiras.
    static let personalFolders = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public",
                                  "Developer", "Projects"]

    /// Nil quando o job pode ser salvo e rodado.
    func problem(home: String = NSHomeDirectory()) -> Problem? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return .noName }
        if locations.isEmpty { return .noLocation }
        if removal == .command, (command ?? []).filter({ !$0.isEmpty }).isEmpty { return .noCommand }
        if let weekly = schedule.weekly, Self.parseWeekly(weekly) == nil { return .badSchedule }
        let home = URL(fileURLWithPath: home).standardizedFileURL.path
        for location in locations {
            let expanded = Self.expand(location.path, home: home)
            let display = location.path
            guard expanded.hasPrefix("/") else { return .notInHome(display) }
            let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
            guard ScanResult.containsPath(standardized, in: home), standardized != home else {
                return standardized == home || ScanResult.containsPath(home, in: standardized)
                    ? .tooBroad(display) : .notInHome(display)
            }
            let relative = String(standardized.dropFirst(home.count + 1))
            let components = relative.split(separator: "/").map(String.init)
            // Curinga logo abaixo da home (`~/*`) varreria tudo.
            if components.first?.contains("*") == true { return .tooBroad(display) }
            if Self.protectedSubtrees.contains(where: { relative == $0 || relative.hasPrefix($0 + "/") }) {
                return .protected(display)
            }
            // `~/Library/*` não cita Mail nem Keychains, mas chega neles.
            if relative.contains("*"), Self.protectedSubtrees.contains(where: { Self.pattern(components, reaches: $0) }) {
                return .protected(display)
            }
            if Self.broadFolders.contains(relative), location.select != .files || location.match.isEmpty {
                return .tooBroad(display)
            }
            if Self.personalFolders.contains(relative) {
                let filtered = !location.match.isEmpty || rules.olderThanDays != nil
                if location.select == .itself || !filtered { return .wipesPersonalFolder(display) }
            }
        }
        return nil
    }

    /// O caminho com curinga pode apontar para `folder`, algo dentro dela ou acima?
    static func pattern(_ components: [String], reaches folder: String) -> Bool {
        zip(components, folder.split(separator: "/").map(String.init)).allSatisfy { fnmatch($0, $1, 0) == 0 }
    }

    static func expand(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return (home as NSString).appendingPathComponent(String(path.dropFirst(2))) }
        return path
    }

    /// `"mon 09:00"` → (dia da semana do Calendar, 1 = domingo; hora; minuto).
    static func parseWeekly(_ text: String) -> (weekday: Int, hour: Int, minute: Int)? {
        let days = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        let parts = text.lowercased().split(separator: " ")
        guard parts.count == 2, let day = days.firstIndex(of: String(parts[0].prefix(3))) else { return nil }
        let time = parts[1].split(separator: ":").compactMap { Int($0) }
        guard time.count == 2, (0..<24).contains(time[0]), (0..<60).contains(time[1]) else { return nil }
        return (day + 1, time[0], time[1])
    }
}
