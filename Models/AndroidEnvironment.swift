// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Onde ficam o SDK, os emuladores e o Gradle deste Mac. Compartilhado por
/// Android SDK, Android Emulators, Gradle Cache e App Leftovers, para que todos
/// concordem sobre o que está em uso.
struct AndroidEnvironment: Sendable {
    let sdk: String
    /// `~/.android`: chaves do adb, caches e, por padrão, os emuladores.
    let userHome: String
    /// Pastas com `<nome>.ini` e `<nome>.avd`.
    let avdHomes: [String]
    let gradleHome: String
    /// O shell de login foi lido? Se não, pode haver emulador ou NDK numa pasta
    /// que só ele conhece: nada do SDK é dado como sem uso.
    var shellWasRead = true
    /// Onde, fora dos projetos, um NDK pode estar escolhido: nome e conteúdo.
    var ndkReferences: [String: String] = [:]

    /// Lê as variáveis do Android e do Gradle do processo ou do shell de login
    /// (espera o shell na primeira vez: chame fora da MainActor). As pastas
    /// padrão entram sempre: emulador a mais só protege mais.
    static func current(home: String = NSHomeDirectory(), tools: ToolPaths = .shared) -> AndroidEnvironment {
        func inHome(_ path: String) -> String { (home as NSString).appendingPathComponent(path) }
        func value(_ name: String) -> String? {
            tools.value(name).map { ($0 as NSString).expandingTildeInPath }
        }
        var avdHomes = [inHome(".android/avd")]
        if let path = value("ANDROID_AVD_HOME") { avdHomes.append(path) }
        for name in ["ANDROID_USER_HOME", "ANDROID_EMULATOR_HOME"] {
            if let path = value(name) { avdHomes.append((path as NSString).appendingPathComponent("avd")) }
        }
        var references: [String: String] = [:]
        for name in ["ANDROID_NDK_HOME", "ANDROID_NDK_ROOT", "NDK_HOME"] { references[name] = value(name) }
        references["~/.cargo/config.toml"] = try? String(contentsOfFile: inHome(".cargo/config.toml"), encoding: .utf8)
        var seen = Set<String>()
        return AndroidEnvironment(
            sdk: inHome("Library/Android/sdk"),
            userHome: inHome(".android"),
            avdHomes: avdHomes.filter { seen.insert(ProjectRoots.canonical($0)).inserted },
            gradleHome: value("GRADLE_USER_HOME") ?? inHome(".gradle"),
            shellWasRead: tools.loginShellWasRead,
            ndkReferences: references
        )
    }
}

/// Um emulador do Android (AVD): a pasta `<nome>.avd` e o `<nome>.ini` que
/// aponta para ela. Dentro ficam os apps, as contas e os dados — nada disso
/// volta depois de apagado.
/// https://developer.android.com/studio/run/emulator-commandline#data-filedir
struct AndroidVirtualDevice: Sendable, Equatable {
    /// O nome que o `emulator -avd` usa (o do arquivo `.ini`).
    let name: String
    let displayName: String
    /// A pasta `.avd`.
    let path: String
    let iniPath: String?
    /// Imagens de sistema que ele usa (`image.sysdir.N`), em caminho absoluto.
    /// Vazia = não deu para ler o `config.ini`.
    let systemImages: [String]
    let apiLevel: Int?
    let lastUsed: Date?

    /// Todos os emuladores de `homes`. Nil se alguma pasta existe e não deu para
    /// ler: quem pergunta não pode concluir que uma imagem está sem uso.
    static func all(in homes: [String], sdk: String) -> [AndroidVirtualDevice]? {
        let fm = FileManager.default
        var devices: [AndroidVirtualDevice] = []
        var seen = Set<String>()
        for home in homes where fm.fileExists(atPath: home) {
            guard let names = try? fm.contentsOfDirectory(atPath: home) else { return nil }
            func add(name: String, path: String, ini: String?) {
                guard seen.insert(ProjectRoots.canonical(path)).inserted else { return }
                devices.append(read(name: name, path: path, ini: ini, sdk: sdk))
            }
            for file in names.sorted() where file.hasSuffix(".ini") {
                let ini = (home as NSString).appendingPathComponent(file)
                let name = String(file.dropLast(4))
                let values = properties(atPath: ini)
                var candidates = [values["path"]].compactMap { $0 }
                if let relative = values["path.rel"] {
                    candidates.append(((home as NSString).deletingLastPathComponent as NSString).appendingPathComponent(relative))
                }
                candidates.append((home as NSString).appendingPathComponent(name + ".avd"))
                if let path = candidates.first(where: fm.fileExists(atPath:)) {
                    add(name: name, path: path, ini: ini)
                } else if let path = values["path"], path.hasPrefix("/Volumes/") {
                    // Emulador num disco desconectado: existe, mas não dá para ler.
                    add(name: name, path: path, ini: ini)
                }
            }
            for folder in names.sorted() where folder.hasSuffix(".avd") {
                add(name: String(folder.dropLast(4)), path: (home as NSString).appendingPathComponent(folder), ini: nil)
            }
        }
        return devices
    }

    private static func read(name: String, path: String, ini: String?, sdk: String) -> AndroidVirtualDevice {
        let config = properties(atPath: (path as NSString).appendingPathComponent("config.ini"))
        let images = config.filter { $0.key.hasPrefix("image.sysdir.") && !$0.value.isEmpty }
            .sorted { $0.key < $1.key }
            .map { $0.value.hasPrefix("/") ? $0.value : (sdk as NSString).appendingPathComponent($0.value) }
        // De trás para frente: a pasta do SDK também pode estar dentro de uma "android-…".
        let target = images.lazy.flatMap { $0.split(separator: "/").reversed() }.compactMap { apiLevel(of: String($0)) }.first
            ?? ini.flatMap { properties(atPath: $0)["target"] }.flatMap(apiLevel(of:))
        let label = config["avd.ini.displayname"] ?? ""
        let fm = FileManager.default
        let lastUsed = ((try? fm.contentsOfDirectory(atPath: path)) ?? [])
            .compactMap { FileSystemHelper.modificationDate(ofPath: (path as NSString).appendingPathComponent($0)) }
            .max()
        return AndroidVirtualDevice(
            name: name,
            displayName: label.isEmpty ? name.replacingOccurrences(of: "_", with: " ") : label,
            path: path, iniPath: ini, systemImages: images, apiLevel: target, lastUsed: lastUsed
        )
    }

    /// `chave=valor` por linha (`.ini` do emulador, `local.properties`).
    static func properties(atPath path: String) -> [String: String] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            values[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        return values
    }

    /// `android-35`, `android-36.1`, `android-34-ext12` → 35, 36, 34.
    static func apiLevel(of folder: String) -> Int? {
        guard folder.hasPrefix("android-") else { return nil }
        return Int(folder.dropFirst("android-".count).prefix(while: \.isNumber))
    }

    /// "Android 15" para a API 35; "API 41" para as que esta versão não conhece.
    static func androidVersion(apiLevel: Int) -> String {
        let versions = [
            21: "5.0", 22: "5.1", 23: "6.0", 24: "7.0", 25: "7.1", 26: "8.0", 27: "8.1", 28: "9", 29: "10",
            30: "11", 31: "12", 32: "12L", 33: "13", 34: "14", 35: "15", 36: "16"
        ]
        return versions[apiLevel].map { "Android \($0)" } ?? "API \(apiLevel)"
    }

    /// O emulador está ligado? `processes` nil (não deu para listar) conta como ligado.
    func isRunning(processes: [RunningProcess]?) -> Bool {
        guard let processes else { return true }
        return Self.runningNames(processes).contains(name.lowercased())
            || Self.isLocked((path as NSString).appendingPathComponent("multiinstance.lock"))
    }

    /// Nomes (minúsculos) dos emuladores ligados: `-avd nome` ou `@nome`. Só conta
    /// o processo do emulador: um script que cita `emulator -avd x` não é um.
    static func runningNames(_ processes: [RunningProcess]) -> Set<String> {
        var names = Set<String>()
        for process in processes where process.name.hasPrefix("qemu-system-") || process.name.hasPrefix("emulator") {
            let words = process.arguments
            for (index, word) in words.enumerated() {
                if word == "-avd", index + 1 < words.count {
                    names.insert(words[index + 1].lowercased())
                } else if word.hasPrefix("@"), word.count > 1 {
                    names.insert(word.dropFirst().lowercased())
                }
            }
        }
        return names
    }

    /// Outro processo segura a trava do arquivo (`flock` ou `fcntl`)? O arquivo
    /// continua lá com o emulador desligado: só a trava conta.
    static func isLocked(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else { return true }
        defer { close(descriptor) }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 { return true }
        flock(descriptor, LOCK_UN)
        var query = Darwin.flock()
        query.l_type = Int16(F_WRLCK)
        query.l_whence = Int16(SEEK_SET)
        return fcntl(descriptor, F_GETLK, &query) == 0 && query.l_type != Int16(F_UNLCK)
    }
}

/// Um processo do usuário: o executável e os argumentos, separados como o kernel
/// os guarda (a linha do `ps` mistura caminho com espaço, argumento e texto de script).
struct RunningProcess: Sendable, Equatable {
    let executable: String
    let arguments: [String]

    /// O nome do executável, sem a pasta.
    var name: String { (executable as NSString).lastPathComponent }

    /// Os processos que dá para ler (os do usuário). Nil se a lista falhar: quem
    /// pergunta trata como "pode estar em uso".
    @Sendable static func all() -> [RunningProcess]? {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return nil }
        // Folga: processos podem nascer entre as duas chamadas.
        var pids = [pid_t](repeating: 0, count: Int(capacity) + 256)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard count > 0 else { return nil }
        return pids.prefix(Int(count)).compactMap(read)
    }

    static func read(pid: pid_t) -> RunningProcess? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return parse(Array(buffer.prefix(size)))
    }

    /// `KERN_PROCARGS2`: argc (Int32), caminho do executável, zeros e os `argc`
    /// argumentos, cada um terminado em zero (o ambiente vem depois e não interessa).
    static func parse(_ bytes: [UInt8]) -> RunningProcess? {
        guard bytes.count > 4 else { return nil }
        let argc = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = 4
        func next() -> String {
            let end = bytes[index...].firstIndex(of: 0) ?? bytes.endIndex
            defer { index = min(end + 1, bytes.endIndex) }
            return String(decoding: bytes[index ..< end], as: UTF8.self)
        }
        let executable = next()
        guard !executable.isEmpty else { return nil }
        while index < bytes.endIndex, bytes[index] == 0 { index += 1 }
        var arguments: [String] = []
        while arguments.count < Int(argc), index < bytes.endIndex { arguments.append(next()) }
        return RunningProcess(executable: executable, arguments: arguments)
    }
}
