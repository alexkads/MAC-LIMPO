// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Onde ficam os projetos de quem usa o app — uma lista só, usada por Project
/// Builds, Rust Targets e .NET.
///
/// Parte das pastas comuns que existirem (`~/Developer`, `~/Documents/GitHub`,
/// `~/IdeaProjects`…), soma os projetos que os outros apps já conhecem (Xcode,
/// VS Code e derivados, IDEs JetBrains, `safe.directory` do git) e aplica o que
/// a pessoa ajustou em Ajustes › Pastas de projeto. Nunca a home inteira, `/`
/// ou `~/Library`: só pastas onde os marcadores de projeto fazem sentido.
///
/// Tudo é leitura de arquivo, sem shell; roda fora da MainActor (os scans).
struct ProjectRoots {
    enum Source: String, Sendable, Hashable {
        /// Pasta comum que existe nesta home.
        case common
        /// Projeto aberto recentemente em outro app.
        case xcode, vscode, jetbrains, git
        /// Acrescentada pela pessoa em Ajustes.
        case user

        var displayName: String {
            switch self {
            case .common: String(localized: "Common folder")
            case .xcode: String(localized: "Recent in Xcode")
            case .vscode: String(localized: "Recent in VS Code")
            case .jetbrains: String(localized: "Recent in JetBrains IDEs")
            case .git: String(localized: "Git safe.directory")
            case .user: String(localized: "Added by you")
            }
        }
    }

    struct Root: Sendable, Hashable, Identifiable {
        let path: String
        let source: Source
        var id: String { path }
    }

    /// Por que uma pasta não pode ser pasta de projeto.
    enum Refusal: Error, Equatable, Sendable {
        case notAFolder, wholeHome, systemFolder, library

        var message: String {
            switch self {
            case .notAFolder: String(localized: "Choose a folder that exists.")
            case .wholeHome:
                String(localized: "Your whole home folder is too broad: choose the folder where your projects live.")
            case .systemFolder: String(localized: "System folders can't be project folders.")
            case .library:
                String(localized: "~/Library holds app data, not projects: its caches have their own categories.")
            }
        }
    }

    /// Pastas onde as ferramentas e as pessoas costumam guardar código.
    static let commonFolders = [
        "Projects", "Developer", "dev", "src", "code", "repos", "workspace", "source", "git",
        "Documents/GitHub", "IdeaProjects", "AndroidStudioProjects", "StudioProjects", "RiderProjects",
        "Sites", "go/src", "Desktop"
    ]

    static let addedKey = "projectRoots.added"
    static let removedKey = "projectRoots.removed"

    let home: String
    let defaults: UserDefaults

    init(home: String = NSHomeDirectory(), defaults: UserDefaults = .standard) {
        self.home = URL(fileURLWithPath: home).standardizedFileURL.path
        self.defaults = defaults
    }

    /// A lista usada pelo app hoje.
    static func current() -> [String] { ProjectRoots().paths() }

    var added: [String] { defaults.stringArray(forKey: Self.addedKey) ?? [] }
    var removed: [String] { defaults.stringArray(forKey: Self.removedKey) ?? [] }

    /// Só os caminhos, já sem pastas aninhadas.
    func paths() -> [String] { roots().map(\.path) }

    /// O que vale agora: comuns + descobertas + acrescentadas − tiradas, sem
    /// repetir uma pasta que já está dentro de outra da lista.
    func roots() -> [Root] {
        let removed = removed.map(Self.canonical)
        var candidates: [Root] = added.map { Root(path: $0, source: .user) }
        candidates += Self.commonFolders.map { Root(path: (home as NSString).appendingPathComponent($0), source: .common) }
        candidates += discovered()
        var result: [Root] = []
        for root in candidates {
            let path = Self.canonical(root.path)
            guard validate(path) == nil,
                  !removed.contains(where: { ScanResult.containsPath(path, in: $0) })
            else { continue }
            if result.contains(where: { ScanResult.containsPath(path, in: $0.path) }) { continue }
            result.removeAll { ScanResult.containsPath($0.path, in: path) }
            result.append(Root(path: path, source: root.source))
        }
        return result.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    // MARK: - Ajustes

    /// Acrescenta uma pasta (e desfaz uma remoção dela). Recusa o que é amplo demais.
    @discardableResult
    func add(_ path: String) -> Refusal? {
        let path = Self.canonical(path)
        if let refusal = validate(path) { return refusal }
        defaults.set(removed.filter { Self.canonical($0) != path }, forKey: Self.removedKey)
        if !added.map(Self.canonical).contains(path) { defaults.set(added + [path], forKey: Self.addedKey) }
        return nil
    }

    /// Tira uma pasta da lista. Uma pasta comum ou descoberta fica lembrada como
    /// tirada, para não voltar no próximo scan.
    func remove(_ path: String) {
        let path = Self.canonical(path)
        defaults.set(added.filter { Self.canonical($0) != path }, forKey: Self.addedKey)
        if !removed.map(Self.canonical).contains(path) { defaults.set(removed + [path], forKey: Self.removedKey) }
    }

    /// Nil quando a pasta pode ser pasta de projeto.
    func validate(_ path: String) -> Refusal? {
        let path = Self.canonical(path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .notAFolder
        }
        let home = Self.canonical(home)
        // A home, `/` ou qualquer pasta que contenha a home.
        if ScanResult.containsPath(home, in: path) { return .wholeHome }
        if ScanResult.containsPath(path, in: (home as NSString).appendingPathComponent("Library"))
            || ScanResult.containsPath(path, in: (home as NSString).appendingPathComponent(".Trash")) {
            return .library
        }
        let system = ["/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/private/etc", "/private/var/db",
                      "/cores", "/opt"]
        if system.contains(where: { ScanResult.containsPath(path, in: $0) }) { return .systemFolder }
        return nil
    }

    /// Caminho absoluto, sem `~`, sem links e sem barra no fim.
    static func canonical(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath().path
    }

    // MARK: - Descoberta

    /// Projetos que outros apps abriram e ainda existem.
    /// Pastas de configuração da home (`~/.config/nvim`, `~/.claude/…`) abertas
    /// num editor ficam de fora: não são projetos, só poluiriam a lista.
    func discovered() -> [Root] {
        let found = Self.xcodeWorkspaces(home: home).map { Root(path: $0, source: .xcode) }
            + Self.vscodeFolders(home: home).map { Root(path: $0, source: .vscode) }
            + Self.jetbrainsProjects(home: home).map { Root(path: $0, source: .jetbrains) }
            + Self.gitSafeDirectories(home: home).map { Root(path: $0, source: .git) }
        let home = Self.canonical(home)
        return found.filter { root in
            let path = Self.canonical(root.path)
            guard ScanResult.containsPath(path, in: home), path != home else { return true }
            return !path.dropFirst(home.count + 1).hasPrefix(".")
        }
    }

    /// Projetos do Xcode: o `info.plist` de cada pasta do DerivedData guarda o
    /// `WorkspacePath`. A pasta de projeto é a que contém o `.xcodeproj`/`.xcworkspace`
    /// (ou o próprio pacote SwiftPM aberto).
    static func xcodeWorkspaces(home: String) -> [String] {
        let derived = (home as NSString).appendingPathComponent("Library/Developer/Xcode/DerivedData")
        return children(of: derived).compactMap { folder in
            let plist = (folder as NSString).appendingPathComponent("info.plist")
            guard let data = FileManager.default.contents(atPath: plist),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let workspace = info["WorkspacePath"] as? String
            else { return nil }
            let ext = (workspace as NSString).pathExtension
            let folderPath = ["xcodeproj", "xcworkspace", "playground"].contains(ext)
                ? (workspace as NSString).deletingLastPathComponent
                : workspace
            return existingFolder(folderPath)
        }
    }

    /// Pastas abertas no VS Code e nos editores feitos a partir dele: cada
    /// `workspaceStorage/<id>/workspace.json` guarda a URI da pasta.
    static let vscodeFamilies = ["Code", "Code - Insiders", "Cursor", "VSCodium", "Windsurf", "Antigravity", "Kiro"]

    static func vscodeFolders(home: String) -> [String] {
        let support = (home as NSString).appendingPathComponent("Library/Application Support")
        return vscodeFamilies.flatMap { family -> [String] in
            let storage = (support as NSString).appendingPathComponent("\(family)/User/workspaceStorage")
            return children(of: storage).compactMap { folder in
                let file = (folder as NSString).appendingPathComponent("workspace.json")
                guard let data = FileManager.default.contents(atPath: file),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let uri = json["folder"] as? String,
                      let url = URL(string: uri), url.isFileURL
                else { return nil }
                return existingFolder(url.path)
            }
        }
    }

    /// Projetos recentes dos IDEs JetBrains e do Android Studio
    /// (`options/recentProjects.xml`, `<entry key="$USER_HOME$/…">`).
    static func jetbrainsProjects(home: String) -> [String] {
        let support = (home as NSString).appendingPathComponent("Library/Application Support")
        let vendors = ["JetBrains", "Google"].map { (support as NSString).appendingPathComponent($0) }
        let files = vendors.flatMap { children(of: $0) }.map {
            ($0 as NSString).appendingPathComponent("options/recentProjects.xml")
        }
        return files.flatMap { file -> [String] in
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
            return matches(of: #"<entry key="([^"]+)""#, in: text).compactMap { key in
                let path = key
                    .replacingOccurrences(of: "$USER_HOME$", with: home)
                    .replacingOccurrences(of: "&amp;", with: "&")
                return path.hasPrefix("/") ? existingFolder(path) : nil
            }
        }
    }

    /// `safe.directory` do git (`[safe] directory = …`) no `~/.gitconfig` e no
    /// `~/.config/git/config`. Lido como texto: chamar `/usr/bin/git` num Mac sem
    /// as ferramentas de linha de comando abre o instalador.
    static func gitSafeDirectories(home: String) -> [String] {
        let files = [".gitconfig", ".config/git/config"].map { (home as NSString).appendingPathComponent($0) }
        return files.flatMap { file -> [String] in
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
            var inSafe = false
            var found: [String] = []
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") { inSafe = line.lowercased().hasPrefix("[safe]") ; continue }
                guard inSafe else { continue }
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2, parts[0].lowercased() == "directory", parts[1] != "*" else { continue }
                let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                let path = value.hasPrefix("~/") ? (home as NSString).appendingPathComponent(String(value.dropFirst(2))) : value
                if path.hasPrefix("/"), let folder = existingFolder(path) { found.append(folder) }
            }
            return found
        }
    }

    private static func children(of folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map {
            (folder as NSString).appendingPathComponent($0)
        }
    }

    private static func existingFolder(_ path: String) -> String? {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue ? path : nil
    }

    private static func matches(of pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }
}
