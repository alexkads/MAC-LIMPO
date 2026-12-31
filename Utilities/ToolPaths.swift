// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Onde ficam as ferramentas de linha de comando de quem usa o app.
///
/// Um app aberto pelo Finder não herda o `PATH` do terminal: sem isto, `cargo`,
/// `node`, `dotnet` ou `flutter` instalados por rustup, nvm, fnm, volta, asdf,
/// mise, Nix ou fvm não eram achados. O resolvedor junta, nesta ordem:
/// 1. o `PATH` (e as variáveis dos gerenciadores, como `NVM_DIR`) do shell de
///    login da pessoa, lido uma vez com timeout;
/// 2. as pastas conhecidas dos gerenciadores que existirem;
/// 3. o `PATH` do próprio processo.
///
/// É o único lugar com essa lista: `ShellExecutor` e os serviços usam daqui.
final class ToolPaths: @unchecked Sendable {
    static let shared = ToolPaths()

    /// Variáveis lidas do shell de login, além do `PATH`.
    static let managerVariables = [
        "NVM_DIR", "FNM_DIR", "VOLTA_HOME", "ASDF_DATA_DIR", "MISE_DATA_DIR", "N_PREFIX",
        "CARGO_HOME", "RUSTUP_HOME", "DOTNET_ROOT", "FVM_CACHE_PATH", "XDG_DATA_HOME", "XDG_CONFIG_HOME",
        "ANDROID_USER_HOME", "ANDROID_AVD_HOME", "ANDROID_EMULATOR_HOME", "GRADLE_USER_HOME",
        "ANDROID_NDK_HOME", "ANDROID_NDK_ROOT", "NDK_HOME", "DOCKER_HOST"
    ]

    private let home: String
    private let processEnvironment: [String: String]
    private let readsLoginShell: Bool
    private let lock = NSLock()
    private var loginEnvironment: [String: String]?
    private var loading = false
    private let loaded = DispatchGroup()

    init(home: String = NSHomeDirectory(), environment: [String: String] = ProcessInfo.processInfo.environment,
         readsLoginShell: Bool = true) {
        self.home = home
        processEnvironment = environment
        self.readsLoginShell = readsLoginShell
    }

    /// O `PATH` completo para rodar ferramentas, sem repetições.
    var path: String {
        let login = loginShellEnvironment()["PATH"].map { $0.split(separator: ":").map(String.init) } ?? []
        let process = (processEnvironment["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        return (login + knownDirectories() + process)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: ":")
    }

    /// Valor de uma variável: a do processo, senão a do shell de login.
    func value(_ name: String) -> String? {
        if let value = processEnvironment[name], !value.isEmpty { return value }
        if let value = loginShellEnvironment()[name], !value.isEmpty { return value }
        return nil
    }

    /// Caminho absoluto de uma ferramenta no `PATH` resolvido, se existir.
    func which(_ tool: String) -> String? {
        for directory in path.split(separator: ":") {
            let candidate = (String(directory) as NSString).appendingPathComponent(tool)
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    // MARK: - Pastas conhecidas

    /// Pastas de binários dos gerenciadores mais comuns que existem nesta home.
    func knownDirectories() -> [String] {
        func inHome(_ relative: String) -> String { (home as NSString).appendingPathComponent(relative) }
        let cargoHome = value("CARGO_HOME") ?? inHome(".cargo")
        let xdgData = value("XDG_DATA_HOME") ?? inHome(".local/share")
        var candidates = [
            "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
            (cargoHome as NSString).appendingPathComponent("bin"),
            inHome(".local/bin"),
            // asdf e mise: shims que escolhem a versão de cada projeto.
            ((value("ASDF_DATA_DIR") ?? inHome(".asdf")) as NSString).appendingPathComponent("shims"),
            ((value("MISE_DATA_DIR") ?? (xdgData as NSString).appendingPathComponent("mise")) as NSString)
                .appendingPathComponent("shims"),
            ((value("VOLTA_HOME") ?? inHome(".volta")) as NSString).appendingPathComponent("bin"),
            value("DOTNET_ROOT") ?? inHome(".dotnet"), inHome(".dotnet/tools"),
            inHome(".bun/bin"), inHome("go/bin"),
            // Flutter: fvm, instalação manual e o pub global.
            inHome("fvm/default/bin"), inHome("development/flutter/bin"), inHome("flutter/bin"), inHome(".pub-cache/bin"),
            // Nix.
            inHome(".nix-profile/bin"), "/nix/var/nix/profiles/default/bin", "/run/current-system/sw/bin"
        ]
        if let prefix = value("N_PREFIX") { candidates.append((prefix as NSString).appendingPathComponent("bin")) }
        // Node padrão do nvm e do fnm (eles só entram no PATH pelo shell).
        candidates += NodeVersionManagers(home: home, tools: self).defaultBinDirectories()
        return candidates.filter { directory in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }

    // MARK: - Shell de login

    /// Variáveis do shell de login, lidas uma vez. Na thread principal não
    /// espera: começa a leitura em segundo plano e responde com o que já tem.
    func loginShellEnvironment() -> [String: String] {
        guard readsLoginShell else { return [:] }
        lock.lock()
        if let loginEnvironment {
            lock.unlock()
            return loginEnvironment
        }
        let shouldStart = !loading
        if shouldStart {
            loading = true
            loaded.enter()
        }
        lock.unlock()
        if shouldStart {
            DispatchQueue.global(qos: .utility).async {
                let environment = Self.readLoginShell(shell: self.processEnvironment["SHELL"] ?? "/bin/zsh")
                self.lock.lock()
                self.loginEnvironment = environment
                self.lock.unlock()
                self.loaded.leave()
            }
        }
        if Thread.isMainThread { return [:] }
        _ = loaded.wait(timeout: .now() + Self.loginShellTimeout + 1)
        lock.lock()
        defer { lock.unlock() }
        return loginEnvironment ?? [:]
    }

    /// O shell de login respondeu? Falso quando ele demora demais ou falha: as
    /// variáveis que só ele define ficam desconhecidas. Espera a leitura.
    var loginShellWasRead: Bool {
        !readsLoginShell || loginShellEnvironment()["PATH"] != nil
    }

    static let loginShellTimeout: TimeInterval = 5
    static let startMarker = "__MACLIMPO_ENV_START__"
    static let endMarker = "__MACLIMPO_ENV_END__"

    /// Roda `<shell> -l -i -c env` entre marcadores: o `.zshrc` de muita gente
    /// imprime coisas (prompt, motd) antes. Timeout curto: um rc que espera
    /// terminal não pode prender o app.
    static func readLoginShell(shell: String, timeout: TimeInterval = loginShellTimeout,
                               environment: [String: String] = [:]) -> [String: String] {
        let allowed = ["/bin/zsh", "/bin/bash", "/bin/sh", "/opt/homebrew/bin/fish", "/usr/local/bin/fish",
                       "/opt/homebrew/bin/bash", "/usr/local/bin/bash", "/opt/homebrew/bin/zsh", "/usr/local/bin/zsh"]
        let shell = allowed.contains(shell) && FileManager.default.isExecutableFile(atPath: shell) ? shell : "/bin/zsh"
        let command = "printf '\(startMarker)'; /usr/bin/env; printf '\(endMarker)'"
        let result = ShellExecutor.shared.runRaw(shell, ["-l", "-i", "-c", command], timeout: timeout,
                                                 environment: ["TERM": "dumb"].merging(environment) { _, given in given })
        guard result.exitCode == 0 || result.output.contains(endMarker) else { return [:] }
        return parseEnvironment(result.output)
    }

    /// Extrai `NOME=valor` entre os marcadores; só `PATH` e as variáveis dos gerenciadores.
    static func parseEnvironment(_ output: String) -> [String: String] {
        guard let start = output.range(of: startMarker),
              let end = output.range(of: endMarker, range: start.upperBound..<output.endIndex)
        else { return [:] }
        let wanted = Set(["PATH"] + managerVariables)
        var environment: [String: String] = [:]
        for line in output[start.upperBound..<end.lowerBound].split(separator: "\n") {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let name = String(line[..<equals])
            if wanted.contains(name) { environment[name] = String(line[line.index(after: equals)...]) }
        }
        return environment
    }
}
