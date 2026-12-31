// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Versões do Node instaladas por cada gerenciador: nvm, fnm, volta, asdf,
/// mise e n. Só leitura de pastas e arquivos de configuração, sem rodar nada.
struct NodeVersionManagers {
    enum Manager: String, CaseIterable, Sendable {
        case nvm, fnm, volta, asdf, mise, n
    }

    /// Uma versão instalada.
    struct Installed: Equatable, Sendable {
        let manager: Manager
        /// Como o gerenciador chama a pasta ("v20.11.1" ou "20.11.1").
        let name: String
        let path: String
        var numbers: [Int] { NodeVersionManagers.numbers(name) }
    }

    /// As versões de um gerenciador e a que ele usa por padrão.
    struct Installation: Equatable, Sendable {
        let manager: Manager
        let versions: [Installed]
        /// Versão padrão como o gerenciador a guarda: exata ("20.11.1"), parcial
        /// ("20", "20.11") ou nil quando não há (ou é um alias como "lts/*").
        let defaultVersion: String?
    }

    let home: String
    let tools: ToolPaths

    init(home: String = NSHomeDirectory(), tools: ToolPaths = .shared) {
        self.home = home
        self.tools = tools
    }

    private func inHome(_ relative: String) -> String { (home as NSString).appendingPathComponent(relative) }

    private var xdgData: String { tools.value("XDG_DATA_HOME") ?? inHome(".local/share") }
    private var xdgConfig: String { tools.value("XDG_CONFIG_HOME") ?? inHome(".config") }

    // MARK: - Pastas de cada gerenciador

    /// nvm: `$NVM_DIR` (a instalação pelo script usa `$XDG_CONFIG_HOME/nvm` quando definido) ou `~/.nvm`.
    var nvmDirectories: [String] {
        [tools.value("NVM_DIR"), (xdgConfig as NSString).appendingPathComponent("nvm"), inHome(".nvm")].compactMap { $0 }
    }

    /// fnm: `$FNM_DIR`, o padrão no macOS (`~/Library/Application Support/fnm`), o XDG e o antigo `~/.fnm`.
    var fnmDirectories: [String] {
        [tools.value("FNM_DIR"), inHome("Library/Application Support/fnm"),
         (xdgData as NSString).appendingPathComponent("fnm"), inHome(".fnm")].compactMap { $0 }
    }

    var voltaDirectory: String { tools.value("VOLTA_HOME") ?? inHome(".volta") }
    var asdfDirectory: String { tools.value("ASDF_DATA_DIR") ?? inHome(".asdf") }
    var miseDirectory: String { tools.value("MISE_DATA_DIR") ?? (xdgData as NSString).appendingPathComponent("mise") }
    /// n: `$N_PREFIX/n/versions/node`; sem a variável, `/usr/local` (padrão) e `~/n` (comum sem sudo).
    var nPrefixes: [String] { [tools.value("N_PREFIX"), inHome("n"), "/usr/local"].compactMap { $0 } }

    // MARK: - Descoberta

    func installations() -> [Installation] {
        var result: [Installation] = []
        var seen = Set<String>()
        func add(_ manager: Manager, _ versionsDir: String, default defaultVersion: String?) {
            let canonical = URL(fileURLWithPath: versionsDir).resolvingSymlinksInPath().path
            guard seen.insert(canonical).inserted else { return }
            let versions = Self.versionFolders(in: versionsDir).map {
                Installed(manager: manager, name: $0, path: (versionsDir as NSString).appendingPathComponent($0))
            }
            guard !versions.isEmpty else { return }
            result.append(Installation(manager: manager, versions: versions, defaultVersion: defaultVersion))
        }
        for dir in nvmDirectories {
            add(.nvm, (dir as NSString).appendingPathComponent("versions/node"),
                default: Self.read((dir as NSString).appendingPathComponent("alias/default")))
        }
        for dir in fnmDirectories {
            add(.fnm, (dir as NSString).appendingPathComponent("node-versions"), default: fnmDefault(in: dir))
        }
        add(.volta, (voltaDirectory as NSString).appendingPathComponent("tools/image/node"), default: voltaDefault())
        add(.asdf, (asdfDirectory as NSString).appendingPathComponent("installs/nodejs"),
            default: Self.toolVersionsDefault(Self.read(inHome(".tool-versions")), tool: "nodejs"))
        add(.mise, (miseDirectory as NSString).appendingPathComponent("installs/node"), default: miseDefault())
        for prefix in nPrefixes {
            // O n copia a versão ativa para o prefixo; a pasta é só o cache dele.
            add(.n, (prefix as NSString).appendingPathComponent("n/versions/node"), default: nil)
        }
        return result
    }

    /// `bin` da versão padrão do nvm e do fnm, que só entram no PATH pelo shell.
    func defaultBinDirectories() -> [String] {
        var directories: [String] = []
        for dir in fnmDirectories {
            directories.append((dir as NSString).appendingPathComponent("aliases/default/bin"))
        }
        for installation in installations() where installation.manager == .nvm {
            // Sem alias, o nvm não põe nada no PATH; usamos a mais nova.
            let newest = installation.versions.max { $0.numbers.lexicographicallyPrecedes($1.numbers) }
            if let keep = installation.versions.last(where: { Self.matches($0.name, installation.defaultVersion) }) ?? newest {
                directories.append((keep.path as NSString).appendingPathComponent("bin"))
            }
        }
        return directories
    }

    // MARK: - Versão padrão de cada um

    /// `aliases/default` é um link para `…/node-versions/v20.11.1/installation`.
    private func fnmDefault(in dir: String) -> String? {
        let alias = (dir as NSString).appendingPathComponent("aliases/default")
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: alias) else { return nil }
        return target.split(separator: "/").first { $0.hasPrefix("v") && Self.numbers(String($0)).count >= 2 }.map(String.init)
    }

    /// `tools/user/platform.json`: `{"node":{"runtime":"20.11.1",…}}`.
    private func voltaDefault() -> String? {
        let file = (voltaDirectory as NSString).appendingPathComponent("tools/user/platform.json")
        guard let data = FileManager.default.contents(atPath: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let node = json["node"] as? [String: Any]
        else { return nil }
        return node["runtime"] as? String
    }

    /// `~/.config/mise/config.toml`: `node = "20"` na seção `[tools]`; senão `~/.tool-versions`.
    private func miseDefault() -> String? {
        let config = (xdgConfig as NSString).appendingPathComponent("mise/config.toml")
        if let text = Self.read(config) {
            var inTools = false
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") { inTools = line == "[tools]"; continue }
                guard inTools else { continue }
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, parts[0] == "node" || parts[0] == "\"node\"" {
                    return parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'[] "))
                        .split(separator: ",").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) }
                }
            }
        }
        return Self.toolVersionsDefault(Self.read(inHome(".tool-versions")), tool: "node")
            ?? Self.toolVersionsDefault(Self.read(inHome(".tool-versions")), tool: "nodejs")
    }

    /// `.tool-versions`: `nodejs 20.11.1 18.19.0` — a primeira é a padrão.
    static func toolVersionsDefault(_ text: String?, tool: String) -> String? {
        guard let text else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count >= 2, parts[0] == tool { return String(parts[1]) }
        }
        return nil
    }

    // MARK: - Regra de manter

    /// Fica a mais nova de cada major e a padrão (exata, ou a mais nova que bate
    /// com uma padrão parcial como "20.11"). O resto pode sair.
    static func protectedVersions(_ installation: Installation) -> [Installed] {
        var newestPerMajor: [Int: Installed] = [:]
        for version in installation.versions {
            let major = version.numbers.first ?? 0
            if let current = newestPerMajor[major], version.numbers.lexicographicallyPrecedes(current.numbers) { continue }
            newestPerMajor[major] = version
        }
        var protected = Array(newestPerMajor.values)
        if let defaultVersion = installation.defaultVersion,
           let match = installation.versions.filter({ matches($0.name, defaultVersion) })
               .max(by: { $0.numbers.lexicographicallyPrecedes($1.numbers) }) {
            protected.append(match)
        }
        return protected
    }

    static func obsoleteVersions(_ installation: Installation) -> [Installed] {
        let keep = Set(protectedVersions(installation).map(\.path))
        return installation.versions.filter { !keep.contains($0.path) }.sorted { $0.name < $1.name }
    }

    /// Pacotes globais instalados numa versão, fora os que vêm com o Node.
    static func globalPackages(_ version: Installed) -> [String] {
        let fm = FileManager.default
        return ["lib/node_modules", "installation/lib/node_modules"].flatMap { relative -> [String] in
            let folder = (version.path as NSString).appendingPathComponent(relative)
            return ((try? fm.contentsOfDirectory(atPath: folder)) ?? [])
                .filter { !$0.hasPrefix(".") && !["npm", "corepack"].contains($0) }
        }.sorted()
    }

    /// A versão `name` atende à padrão `defaultVersion` ("20", "v20.11", "20.11.1")?
    static func matches(_ name: String, _ defaultVersion: String?) -> Bool {
        guard let defaultVersion else { return false }
        let wanted = numbers(defaultVersion)
        guard !wanted.isEmpty, defaultVersion.trimmingCharacters(in: CharacterSet(charactersIn: "v")).first?.isNumber == true
        else { return false }
        return Array(numbers(name).prefix(wanted.count)) == wanted
    }

    /// "v20.11.1" ou "20.11.1" → [20, 11, 1]; nil-safe para nomes estranhos.
    static func numbers(_ version: String) -> [Int] {
        let trimmed = version.hasPrefix("v") ? String(version.dropFirst()) : version
        return trimmed.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }

    /// Pastas de versão de verdade: começam por número (com ou sem `v`) e não
    /// são links (o mise cria `20 -> 20.11.1`, `latest -> …`).
    static func versionFolders(in directory: String) -> [String] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: directory)) ?? []).filter { name in
            let digits = name.hasPrefix("v") ? name.dropFirst() : Substring(name)
            guard digits.first?.isNumber == true, digits.contains(".") else { return false }
            let path = (directory as NSString).appendingPathComponent(name)
            let type = (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
            return type == .typeDirectory
        }.sorted()
    }

    private static func read(_ path: String) -> String? {
        (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
