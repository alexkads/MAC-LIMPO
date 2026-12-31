// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import AppKit
import Foundation

/// O que está aberto agora, para não apagar algo embaixo de quem usa: apps pelo
/// bundle id e processos (servidores MCP do `npx` e do `uvx`, navegadores do
/// Playwright, builds) pelo executável e pelos argumentos.
struct Activity: Sendable {
    /// Bundle ids dos apps abertos, em minúsculas.
    var apps: Set<String> = []
    /// Nil = não deu para listar: tudo conta como em uso.
    var processes: [RunningProcess]? = []

    @Sendable static func current() -> Activity {
        Activity(
            apps: Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() }),
            processes: RunningProcess.all()
        )
    }

    /// O app `bundleID` (ou um ajudante dele, `bundleID.helper`) está aberto?
    func isOpen(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return apps.contains { $0 == id || $0.hasPrefix(id + ".") }
    }

    /// Quem usa `path`, para a mensagem; nil = ninguém.
    func user(of path: String) -> String? {
        guard let processes else { return String(localized: "an unknown process") }
        return processes.first { $0.uses(path) }?.name
    }
}

/// Um processo do usuário: o executável e os argumentos, separados como o kernel
/// os guarda (a linha do `ps` mistura caminho com espaço, argumento e texto de script).
struct RunningProcess: Sendable, Equatable {
    let executable: String
    let arguments: [String]

    /// O nome do executável, sem a pasta.
    var name: String { (executable as NSString).lastPathComponent }

    /// Shells recebem o script inteiro como argumento: citar um caminho não é usá-lo.
    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish"]

    /// O processo roda de dentro de `path`, ou recebeu algo de lá como argumento?
    func uses(_ path: String) -> Bool {
        let inside = path + "/"
        if executable == path || executable.hasPrefix(inside) { return true }
        guard !Self.shells.contains(name) else { return false }
        return arguments.contains { $0 == path || $0.contains(inside) || $0.hasSuffix("=" + path) }
    }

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
