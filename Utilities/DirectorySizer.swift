// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Darwin
import Foundation
import os
import Synchronization

/// Mede o espaço ocupado por pastas no próprio processo, com todos os núcleos.
///
/// Antes cada medição era um processo `du`, rebaixado a `utility` pelo
/// `taskpolicy`, com no máximo quatro ao mesmo tempo no app inteiro (o antigo
/// `duGate`) e uma thread presa esperando cada um. Aqui há um grupo fixo de
/// threads dedicadas — quantas o `ScanTuning` acha certo para o disco da home
/// nesta máquina (uma por núcleo ativo no SSD, duas num HD, quatro num volume
/// de rede) — puxando pastas de uma fila única, compartilhada por todas as
/// medições em curso. Cada pasta é lida com `getattrlistbulk(2)` (nome, tipo,
/// tamanho alocado, inode e número de links de muitas entradas por chamada),
/// como o Disk X-Ray faz; as subpastas voltam para a fila, então uma pasta
/// enorme se espalha por todos os workers em vez de ocupar um só.
///
/// Conta o que o `du -sk` conta: o tamanho alocado (blocos) de cada arquivo,
/// hard links uma vez só (por raiz), sem seguir links simbólicos. Não atravessa
/// pontos de montagem. Raízes que não existem ficam de fora do resultado, como
/// o `du` as deixava.
///
/// As threads nunca são as do pool cooperativo do Swift: a leitura de disco
/// bloqueia, e bloquear o pool cooperativo atrasa todas as outras tarefas do
/// app. Quem chama de código `async` suspende (`sizes(of:)`) sem prender thread.
final class DirectorySizer: @unchecked Sendable {
    static let shared = DirectorySizer(tuning: ScanTuning.recommended(for: NSHomeDirectory()))

    let workerCount: Int
    private let bufferSize: Int
    private let condition = NSCondition()
    /// Pilha (LIFO): desce em profundidade, então a fila fica pequena mesmo em
    /// árvores com milhões de pastas.
    private var jobs: [Job] = []
    private var started = false

    static let signposter = OSSignposter(subsystem: "com.alexkads.MAC-LIMPO", category: "DirectorySizer")

    init(tuning: ScanTuning) {
        workerCount = tuning.threads
        // Cada worker tem um buffer próprio; 256 KiB cabem milhares de entradas
        // por chamada sem pesar na memória com 16 threads.
        bufferSize = min(tuning.bufferSize, 256 * 1024)
    }

    // MARK: - API

    /// Tamanho de cada raiz que existe, sem bloquear a thread de quem chama.
    /// Cancelar a `Task` abandona o que falta ler.
    func sizes(of paths: [String]) async -> [String: Int64] {
        guard !paths.isEmpty else { return [:] }
        let request = Request(roots: paths, cancellation: nil)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                request.onFinish = { continuation.resume(returning: $0) }
                submit(request)
            }
        } onCancel: {
            request.cancelledByTask.withLock { $0 = true }
        }
    }

    /// Versão que bloqueia a thread de quem chama até terminar. Não use de
    /// código `async` (prenderia uma thread do pool cooperativo).
    @available(*, noasync, message: "Use await sizes(of:)")
    func sizesBlocking(of paths: [String], cancellation: CancellationFlag? = nil) -> [String: Int64] {
        guard !paths.isEmpty else { return [:] }
        let request = Request(roots: paths, cancellation: cancellation)
        let done = DispatchSemaphore(value: 0)
        let result = Mutex<[String: Int64]>([:])
        request.onFinish = { sizes in
            result.withLock { $0 = sizes }
            done.signal()
        }
        submit(request)
        done.wait()
        return result.withLock { $0 }
    }

    // MARK: - Pedidos e fila

    private struct Job {
        let request: Request
        let root: Int
        let path: String
        let device: Int32
    }

    /// Uma medição: as raízes, os totais e quantas pastas ainda faltam. O estado
    /// mutável só é tocado com o `condition` do medidor travado.
    private final class Request: @unchecked Sendable {
        let roots: [String]
        let cancellation: CancellationFlag?
        let cancelledByTask = Mutex(false)
        var totals: [Int64]
        var exists: [Bool]
        var hardLinks: [Set<UInt64>]
        var pending = 0
        var onFinish: (([String: Int64]) -> Void)?
        let signpostID: OSSignpostID
        var signpostState: OSSignpostIntervalState?

        init(roots: [String], cancellation: CancellationFlag?) {
            self.roots = roots
            self.cancellation = cancellation
            totals = Array(repeating: 0, count: roots.count)
            exists = Array(repeating: false, count: roots.count)
            hardLinks = Array(repeating: [], count: roots.count)
            signpostID = DirectorySizer.signposter.makeSignpostID()
        }

        var isCancelled: Bool {
            cancellation?.isCancelled == true || cancelledByTask.withLock { $0 }
        }

        func result() -> [String: Int64] {
            var sizes: [String: Int64] = [:]
            for index in roots.indices where exists[index] {
                sizes[roots[index], default: 0] += totals[index]
            }
            return sizes
        }
    }

    private func submit(_ request: Request) {
        var newJobs: [Job] = []
        for (index, path) in request.roots.enumerated() {
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            request.exists[index] = true
            if info.st_mode & S_IFMT == S_IFDIR {
                newJobs.append(Job(request: request, root: index, path: path, device: info.st_dev))
            } else {
                // Arquivo ou link simbólico na raiz: o que ele mesmo ocupa.
                request.totals[index] = Int64(info.st_blocks) * 512
            }
        }
        condition.lock()
        startWorkersIfNeeded()
        request.signpostState = Self.signposter.beginInterval("measure", id: request.signpostID, "\(request.roots.count) roots")
        if newJobs.isEmpty {
            condition.unlock()
            finish(request)
            return
        }
        request.pending = newJobs.count
        jobs.append(contentsOf: newJobs)
        condition.broadcast()
        condition.unlock()
    }

    private func finish(_ request: Request) {
        if let state = request.signpostState {
            Self.signposter.endInterval("measure", state)
        }
        let callback = request.onFinish
        request.onFinish = nil
        callback?(request.isCancelled ? [:] : request.result())
    }

    /// Com o `condition` travado.
    private func startWorkersIfNeeded() {
        guard !started else { return }
        started = true
        for index in 0 ..< workerCount {
            let thread = Thread { [unowned self] in self.workLoop() }
            thread.name = "MAC-LIMPO.DirectorySizer.\(index)"
            // A pessoa espera estes números no popover; em `.utility` o macOS
            // estrangularia o I/O atrás de qualquer outra coisa.
            thread.qualityOfService = .userInitiated
            thread.stackSize = 1 << 20
            thread.start()
        }
    }

    private func workLoop() {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            condition.lock()
            while jobs.isEmpty { condition.wait() }
            let job = jobs.removeLast()
            condition.unlock()

            let read: Listing = job.request.isCancelled ? Listing() : list(job.path, device: job.device, buffer: buffer)

            condition.lock()
            let request = job.request
            request.totals[job.root] += read.allocated
            for id in read.linkedFiles where !request.hardLinks[job.root].insert(id.fileID).inserted {
                request.totals[job.root] -= id.allocated
            }
            if !request.isCancelled, !read.subdirectories.isEmpty {
                request.pending += read.subdirectories.count
                jobs.append(contentsOf: read.subdirectories.map {
                    Job(request: request, root: job.root, path: $0, device: job.device)
                })
                if read.subdirectories.count > 1 { condition.broadcast() } else { condition.signal() }
            }
            request.pending -= 1
            let done = request.pending == 0
            condition.unlock()
            if done { finish(request) }
        }
    }

    // MARK: - Leitura de uma pasta

    private struct Listing {
        var allocated: Int64 = 0
        var subdirectories: [String] = []
        /// Arquivos com mais de um link: contam uma vez por raiz.
        var linkedFiles: [(fileID: UInt64, allocated: Int64)] = []
    }

    private static let attrCmnName: UInt32 = 0x0000_0001
    private static let attrCmnDevID: UInt32 = 0x0000_0002
    private static let attrCmnObjType: UInt32 = 0x0000_0008
    private static let attrCmnModTime: UInt32 = 0x0000_0400
    private static let attrCmnFileID: UInt32 = 0x0200_0000
    private static let attrCmnError: UInt32 = 0x2000_0000
    private static let attrCmnReturnedAttrs: UInt32 = 0x8000_0000
    private static let attrDirMountStatus: UInt32 = 0x0000_0004
    private static let dirMountStatusMountPoint: UInt32 = 0x0000_0001
    private static let attrFileLinkCount: UInt32 = 0x0000_0001
    private static let attrFileTotalSize: UInt32 = 0x0000_0002
    private static let attrFileAllocSize: UInt32 = 0x0000_0004
    private static let fsoptPackInvalAttrs: UInt64 = 0x0000_0008
    private static let vdir: UInt32 = 2

    /// Uma pasta inteira com `getattrlistbulk` (o mesmo layout do `DiskScanner`).
    private func list(_ path: String, device: Int32, buffer: UnsafeMutableRawPointer) -> Listing {
        var listing = Listing()
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return listing }
        defer { close(fd) }

        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = Self.attrCmnReturnedAttrs | Self.attrCmnError | Self.attrCmnName | Self.attrCmnDevID
            | Self.attrCmnObjType | Self.attrCmnModTime | Self.attrCmnFileID
        attributes.dirattr = Self.attrDirMountStatus
        attributes.fileattr = Self.attrFileLinkCount | Self.attrFileTotalSize | Self.attrFileAllocSize
        let prefix = path.hasSuffix("/") ? path : path + "/"

        while true {
            let count = getattrlistbulk(fd, &attributes, buffer, bufferSize, Self.fsoptPackInvalAttrs)
            if count <= 0 { break }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0 ..< Int(count) {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                defer { entry += length }
                var field = entry + 24
                let error = field.loadUnaligned(as: UInt32.self); field += 4
                let nameReference = field
                let nameOffset = Int(field.loadUnaligned(as: Int32.self))
                let nameLength = Int(field.loadUnaligned(fromByteOffset: 4, as: UInt32.self)); field += 8
                let entryDevice = field.loadUnaligned(as: Int32.self); field += 4
                let type = field.loadUnaligned(as: UInt32.self); field += 4
                field += 16 // data de modificação (timespec), não usada
                let fileID = field.loadUnaligned(as: UInt64.self); field += 8
                let isDirectoryEntry = entry.loadUnaligned(fromByteOffset: 12, as: UInt32.self) != 0
                guard error == 0 else { continue }
                if isDirectoryEntry || type == Self.vdir {
                    let mountStatus = isDirectoryEntry ? field.loadUnaligned(as: UInt32.self) : 0
                    guard entryDevice == device, mountStatus & Self.dirMountStatusMountPoint == 0 else { continue }
                    let name = UnsafeRawBufferPointer(start: nameReference + nameOffset, count: max(0, nameLength - 1))
                    listing.subdirectories.append(prefix + String(decoding: name, as: UTF8.self))
                } else {
                    let linkCount = field.loadUnaligned(as: UInt32.self); field += 4
                    field += 8 // tamanho lógico
                    let allocated = field.loadUnaligned(as: Int64.self)
                    listing.allocated += allocated
                    if linkCount > 1 { listing.linkedFiles.append((fileID, allocated)) }
                }
            }
        }
        return listing
    }
}
