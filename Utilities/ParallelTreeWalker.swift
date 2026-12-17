// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Darwin
import Foundation
import os
import Synchronization

/// Percorre uma árvore de pastas com várias threads, lendo cada pasta de uma
/// vez com `getattrlistbulk(2)`.
///
/// Substitui o `FileManager.enumerator` nas buscas em `~/Projects` (Rust
/// Targets procura `Cargo.toml`, Project Builds procura `node_modules`,
/// `.next`, `bin/obj`…): o enumerador lê uma entrada por vez numa thread só e,
/// para cada uma, pede os atributos de novo. Aqui cada pasta vira uma lista de
/// entradas (nome e tipo) numa ou poucas chamadas, e as subpastas que o
/// visitante manda descer voltam para uma pilha compartilhada pelos workers —
/// quantos o `ScanTuning` acha certo para o disco.
///
/// O visitante decide tudo: recebe a pasta e as entradas e devolve quais
/// subpastas descer. É chamado em várias threads ao mesmo tempo (`@Sendable`).
/// Não atravessa pontos de montagem nem segue links simbólicos.
enum ParallelTreeWalker {
    struct Entry: Sendable {
        enum Kind: Sendable { case directory, file, symlink, other }
        let name: String
        let kind: Kind
    }

    /// Extensões de pacote (o `.skipsPackageDescendants` do enumerador):
    /// bundles do macOS não guardam projetos.
    static let packageExtensions: Set<String> = [
        "app", "framework", "bundle", "plugin", "kext", "xcodeproj", "xcworkspace", "xcassets",
        "photoslibrary", "musiclibrary", "tvlibrary", "rtfd", "pages", "numbers", "key", "playground",
        "xcarchive", "dSYM", "lproj", "appex", "xpc", "mlmodelc", "car"
    ]

    static let signposter = OSSignposter(subsystem: "com.alexkads.MAC-LIMPO", category: "TreeWalker")

    /// Percorre `root` (o próprio `root` também é visitado). Bloqueia até o fim;
    /// chame de uma thread que pode bloquear (GCD, `IOExecutor`), nunca do pool
    /// cooperativo.
    @available(*, noasync, message: "Bloqueia a thread; chame de dentro de runBlocking ou do IOExecutor")
    static func walk(
        _ root: String,
        threads: Int = ScanTuning.recommended(for: NSHomeDirectory()).threads,
        cancellation: CancellationFlag? = nil,
        visit: @Sendable (_ directory: String, _ entries: [Entry]) -> [String]
    ) {
        var info = stat()
        guard lstat(root, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return }
        let state = signposter.beginInterval("walk", id: signposter.makeSignpostID(), "\(root)")
        defer { signposter.endInterval("walk", state) }

        let device = info.st_dev
        let queue = WorkStack(first: root)
        DispatchQueue.concurrentPerform(iterations: max(1, threads)) { _ in
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
            defer { buffer.deallocate() }
            while let directory = queue.pop() {
                var children: [String] = []
                if cancellation?.isCancelled != true {
                    let entries = list(directory, device: device, buffer: buffer)
                    let prefix = directory.hasSuffix("/") ? directory : directory + "/"
                    let names = Set(entries.lazy.filter { $0.kind == .directory }.map(\.name))
                    children = visit(directory, entries).filter { child in
                        // Só desce no que é subpasta real desta pasta e não é pacote.
                        guard child.hasPrefix(prefix) else { return false }
                        let name = String(child.dropFirst(prefix.count))
                        return names.contains(name) && !packageExtensions.contains((name as NSString).pathExtension)
                    }
                }
                queue.finish(adding: children)
            }
        }
    }

    // MARK: - Pilha compartilhada

    /// Pilha de pastas a ler e quantas estão em leitura; termina quando não há
    /// nada na pilha nem em leitura.
    private final class WorkStack: @unchecked Sendable {
        private let condition = NSCondition()
        private var stack: [String]
        private var inFlight = 0

        init(first: String) {
            stack = [first]
        }

        func pop() -> String? {
            condition.lock()
            defer { condition.unlock() }
            while stack.isEmpty {
                if inFlight == 0 { return nil }
                condition.wait()
            }
            inFlight += 1
            return stack.removeLast()
        }

        func finish(adding children: [String]) {
            condition.lock()
            stack.append(contentsOf: children)
            inFlight -= 1
            // Acorda quem espera: há trabalho novo, ou acabou tudo.
            if !children.isEmpty || (inFlight == 0 && stack.isEmpty) { condition.broadcast() }
            condition.unlock()
        }
    }

    // MARK: - Leitura de uma pasta

    private static let bufferSize = 128 * 1024
    private static let attrCmnName: UInt32 = 0x0000_0001
    private static let attrCmnDevID: UInt32 = 0x0000_0002
    private static let attrCmnObjType: UInt32 = 0x0000_0008
    private static let attrCmnError: UInt32 = 0x2000_0000
    private static let attrCmnReturnedAttrs: UInt32 = 0x8000_0000
    private static let attrDirMountStatus: UInt32 = 0x0000_0004
    private static let dirMountStatusMountPoint: UInt32 = 0x0000_0001
    private static let fsoptPackInvalAttrs: UInt64 = 0x0000_0008
    private static let vreg: UInt32 = 1
    private static let vdir: UInt32 = 2
    private static let vlnk: UInt32 = 5

    static func list(_ path: String, device: Int32, buffer: UnsafeMutableRawPointer) -> [Entry] {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrCmnReturnedAttrs | attrCmnError | attrCmnName | attrCmnDevID | attrCmnObjType
        attributes.dirattr = attrDirMountStatus
        var entries: [Entry] = []
        while true {
            let count = getattrlistbulk(fd, &attributes, buffer, bufferSize, fsoptPackInvalAttrs)
            if count <= 0 { break }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0 ..< Int(count) {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                defer { entry += length }
                // length(4) + attribute_set_t(20), erro, nome, dispositivo, tipo
                // e, nas pastas, o estado de montagem.
                var field = entry + 24
                let error = field.loadUnaligned(as: UInt32.self); field += 4
                let nameReference = field
                let nameOffset = Int(field.loadUnaligned(as: Int32.self))
                let nameLength = Int(field.loadUnaligned(fromByteOffset: 4, as: UInt32.self)); field += 8
                let entryDevice = field.loadUnaligned(as: Int32.self); field += 4
                let type = field.loadUnaligned(as: UInt32.self); field += 4
                guard error == 0 else { continue }
                let name = String(decoding: UnsafeRawBufferPointer(start: nameReference + nameOffset,
                                                                   count: max(0, nameLength - 1)), as: UTF8.self)
                let kind: Entry.Kind
                switch type {
                case vdir:
                    let returnsDirectoryAttributes = entry.loadUnaligned(fromByteOffset: 12, as: UInt32.self) != 0
                    let mountStatus = returnsDirectoryAttributes ? field.loadUnaligned(as: UInt32.self) : 0
                    // Outro volume ou ponto de montagem: fica como "outro", sem descer.
                    kind = entryDevice == device && mountStatus & dirMountStatusMountPoint == 0 ? .directory : .other
                case vreg: kind = .file
                case vlnk: kind = .symlink
                default: kind = .other
                }
                entries.append(Entry(name: name, kind: kind))
            }
        }
        return entries
    }
}
