// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Os ecossistemas de desenvolvimento que o MAC-LIMPO reconhece, cada um com as
/// categorias que guardam o seu lixo e as ferramentas que indicam que ele está
/// em uso. Usado pelo resumo "Your dev stack" dos Ajustes e pela ferramenta
/// `dev_environment` do servidor MCP — a mesma fonte para os dois.
///
/// Uma categoria pertence a no máximo um ecossistema. As que servem a todos
/// (Docker, IDEs, Homebrew, agentes de IA) ficam em `sharedCategories`, e
/// "Project Builds" (node_modules, bin/obj, .build, build do Gradle e do
/// Flutter) aparece à parte porque mistura todos.
enum DevEcosystem: String, CaseIterable, Identifiable {
    case node
    case dotnet
    case swift
    case kotlin
    case flutter
    case rust

    var id: String {
        rawValue
    }

    /// Nome do ecossistema — nomes próprios, iguais em todos os idiomas.
    var displayName: String {
        switch self {
        case .node: "Node.js"
        case .dotnet: ".NET"
        case .swift: "Swift & Xcode"
        case .kotlin: "Kotlin & Android"
        case .flutter: "Flutter & Dart"
        case .rust: "Rust"
        }
    }

    var icon: String {
        switch self {
        case .node: "hexagon.fill"
        case .dotnet: "square.stack.3d.up.fill"
        case .swift: "swift"
        case .kotlin: "k.square.fill"
        case .flutter: "bird.fill"
        case .rust: "gearshape.2.fill"
        }
    }

    var categories: [CleaningCategory] {
        switch self {
        case .node: [.nvmVersions, .pnpm, .bunCache, .expoCache, .playwright, .cypress]
        case .dotnet: [.nugetCache, .dotnetSdks]
        case .swift: [.xcodeCache, .iosSimulators]
        case .kotlin: [.androidSDK, .androidEmulators, .gradleCache, .kotlinNative]
        case .flutter: [.pubCache, .dartAnalysis]
        case .rust: [.cargo, .rustTargets, .cargoBuildCache]
        }
    }

    /// Categorias de desenvolvimento que servem a vários ecossistemas.
    static let sharedCategories: [CleaningCategory] = [
        .development, .devPackages, .docker, .ideCache, .homebrew, .devApiTools,
        .terminalLogs, .goCache, .zedCache, .aiTools, .aiModels
    ]

    static func ecosystem(of category: CleaningCategory) -> DevEcosystem? {
        allCases.first { $0.categories.contains(category) }
    }

    /// Ferramentas que provam o ecossistema: nome do comando e o argumento de
    /// versão. Procuradas só nos caminhos de instalação conhecidos.
    var tools: [(command: String, versionArgument: String)] {
        switch self {
        case .node: [
                ("node", "--version"),
                ("npm", "--version"),
                ("pnpm", "--version"),
                ("bun", "--version"),
                ("yarn", "--version")
            ]
        case .dotnet: [("dotnet", "--version")]
        case .swift: [("swift", "--version")]
        case .kotlin: [("kotlin", "-version"), ("gradle", "--version"), ("java", "-version")]
        case .flutter: [("flutter", "--version"), ("dart", "--version")]
        case .rust: [("rustc", "--version"), ("cargo", "--version")]
        }
    }

    /// Pastas cuja existência já indica o ecossistema, mesmo sem o comando no
    /// PATH (SDK instalado pelo Android Studio, Xcode sem CLT no PATH...).
    var markerPaths: [String] {
        switch self {
        case .node: ["~/.nvm/versions/node", "~/.npm", "~/Library/pnpm", "~/.volta", "~/.local/share/fnm",
                     "~/.local/share/mise/installs/node", "~/.asdf/installs/nodejs", "~/n"]
        case .dotnet: ["~/.dotnet", "~/.nuget/packages", "/usr/local/share/dotnet"]
        case .swift: ["/Applications/Xcode.app", "/Library/Developer/CommandLineTools", "~/Library/Developer/Xcode"]
        case .kotlin: ["~/.gradle", "~/.konan", "~/Library/Android/sdk"]
        case .flutter: ["~/.pub-cache", "~/.dartServer", "~/development/flutter", "~/flutter"]
        case .rust: ["~/.cargo/bin", "~/.rustup"]
        }
    }

    /// Onde os comandos costumam estar. O app abre sem o PATH do terminal, então
    /// procura nos lugares de instalação conhecidos em vez de perguntar ao shell.
    static func searchDirectories(home: String = NSHomeDirectory()) -> [String] {
        var dirs = [
            "/opt/homebrew/bin", "/usr/local/bin", "/usr/local/share/dotnet",
            "\(home)/.cargo/bin", "\(home)/.dotnet", "\(home)/.dotnet/tools", "\(home)/.bun/bin",
            "\(home)/.local/bin", "\(home)/Library/pnpm", "\(home)/.volta/bin",
            "\(home)/development/flutter/bin", "\(home)/flutter/bin", "\(home)/fvm/default/bin",
            "\(home)/.sdkman/candidates/kotlin/current/bin", "\(home)/.sdkman/candidates/gradle/current/bin",
            "/usr/bin"
        ]
        // nvm: a versão mais nova instalada (a padrão não está no ambiente do app).
        let nvm = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
            let newest = versions.filter { $0.hasPrefix("v") }
                .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                .first
            if let newest { dirs.insert("\(nvm)/\(newest)/bin", at: 0) }
        }
        // O PATH do terminal e as pastas do nvm, fnm, volta, asdf, mise e n (ToolPaths).
        let resolved = home == NSHomeDirectory() ? ToolPaths.shared.path : ToolPaths(home: home, readsLoginShell: false).path
        let path = resolved.split(separator: ":").map(String.init)
        for dir in path where !dirs.contains(dir) {
            dirs.append(dir)
        }
        return dirs
    }

    /// Caminho do executável `command`, ou nil. `/usr/bin/swift` só conta com
    /// Xcode ou Command Line Tools instalados: o atalho do sistema sozinho abre
    /// o diálogo de instalação quando executado.
    static func locate(_ command: String, in directories: [String]) -> String? {
        let fm = FileManager.default
        for dir in directories {
            let candidate = (dir as NSString).appendingPathComponent(command)
            guard fm.isExecutableFile(atPath: candidate) else { continue }
            if dir == "/usr/bin", ["swift", "java"].contains(command), !hasDeveloperTools(for: command) { continue }
            return candidate
        }
        return nil
    }

    /// `/usr/bin/swift` e `/usr/bin/java` são atalhos que, sem o que apontam,
    /// abrem um diálogo do sistema em vez de responder.
    private static func hasDeveloperTools(for command: String) -> Bool {
        let fm = FileManager.default
        switch command {
        case "swift":
            return fm.fileExists(atPath: "/var/db/xcode_select_link")
                || fm.fileExists(atPath: "/Library/Developer/CommandLineTools/usr/bin/swift")
        case "java":
            let jvms = (try? fm.contentsOfDirectory(atPath: "/Library/Java/JavaVirtualMachines")) ?? []
            return !jvms.isEmpty
        default:
            return true
        }
    }

    /// Primeira linha útil da saída de `--version` (o `java` responde no stderr;
    /// o `gradle` abre com uma linha de traços).
    static func versionLine(output: String, error: String) -> String? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? error : output
        return text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { line in !line.isEmpty && line.contains(where: \.isNumber) && !line.allSatisfy { $0 == "-" } }
    }

    /// Detecção: quais ferramentas estão instaladas (com a versão) e se alguma
    /// pasta do ecossistema existe. Roda processos: chame fora da MainActor.
    func detect(home: String = NSHomeDirectory()) -> Detection {
        let directories = Self.searchDirectories(home: home)
        var found: [Detection.Tool] = []
        for tool in tools {
            guard let path = Self.locate(tool.command, in: directories) else { continue }
            // npm, pnpm e yarn são scripts `#!/usr/bin/env node`: o PATH precisa do node.
            let result = ShellExecutor.shared.run(
                path,
                [tool.versionArgument],
                timeout: 15,
                environment: ["PATH": (directories + ["/bin"]).joined(separator: ":")]
            )
            found.append(Detection.Tool(
                name: tool.command,
                path: path,
                version: Self.versionLine(output: result.output, error: result.error)
            ))
        }
        let markers = markerPaths
            .map { ($0 as NSString).expandingTildeInPath }
            .filter { FileManager.default.fileExists(atPath: $0) }
        return Detection(ecosystem: self, tools: found, markers: markers)
    }

    struct Detection {
        struct Tool {
            let name: String
            let path: String
            let version: String?
        }

        let ecosystem: DevEcosystem
        let tools: [Tool]
        let markers: [String]

        var isPresent: Bool {
            !tools.isEmpty || !markers.isEmpty
        }
    }
}
