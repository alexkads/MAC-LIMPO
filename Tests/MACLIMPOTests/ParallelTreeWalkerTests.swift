// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Synchronization
import XCTest
@testable import MAC_LIMPO

/// O percurso paralelo visita o mesmo que o `FileManager.enumerator` visitaria,
/// respeitando o que o visitante manda descer.
final class ParallelTreeWalkerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("walker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func touch(_ relative: String) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    /// Visita a árvore inteira quando o visitante desce em tudo.
    private func walkAll(threads: Int = 4, cancellation: CancellationFlag? = nil) -> (dirs: Set<String>, files: Set<String>) {
        let seen = Mutex<(dirs: Set<String>, files: Set<String>)>(([], []))
        ParallelTreeWalker.walk(root.path, threads: threads, cancellation: cancellation) { directory, entries in
            seen.withLock { state in
                state.dirs.insert(directory)
                for entry in entries where entry.kind != .directory { state.files.insert(directory + "/" + entry.name) }
            }
            return entries.filter { $0.kind == .directory }.map { directory + "/" + $0.name }
        }
        return seen.withLock { $0 }
    }

    func testVisitsEveryFolderOnceWithManyThreads() throws {
        for index in 0 ..< 60 {
            try touch("a\(index % 4)/b\(index % 6)/c\(index % 3)/file\(index).txt")
        }
        var expected: Set<String> = [root.path]
        let enumerator = FileManager.default.enumerator(atPath: root.path)!
        while let relative = enumerator.nextObject() as? String {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: root.path + "/" + relative, isDirectory: &isDir)
            if isDir.boolValue { expected.insert(root.path + "/" + relative) }
        }
        for threads in [1, 3, 8] {
            XCTAssertEqual(walkAll(threads: threads).dirs, expected, "threads=\(threads)")
        }
        XCTAssertEqual(walkAll().files.count, 60)
    }

    func testDescendsOnlyWhereTheVisitorSays() throws {
        try touch("keep/inner/file.txt")
        try touch("skip/inner/file.txt")
        let seen = Mutex<Set<String>>([])
        ParallelTreeWalker.walk(root.path, threads: 2) { directory, entries in
            seen.withLock { _ = $0.insert(directory) }
            return entries.filter { $0.kind == .directory && $0.name != "skip" }.map { directory + "/" + $0.name }
        }
        let visited = seen.withLock { $0 }
        XCTAssertTrue(visited.contains(root.path + "/keep/inner"))
        XCTAssertFalse(visited.contains(root.path + "/skip"))
    }

    /// Pacotes, links simbólicos e caminhos que não são filhos reais não são percorridos.
    func testSkipsPackagesSymlinksAndForeignPaths() throws {
        try touch("Some.app/Contents/Info.plist")
        try touch("real/file.txt")
        try FileManager.default.createSymbolicLink(atPath: root.path + "/link", withDestinationPath: root.path + "/real")
        let seen = Mutex<[String: [ParallelTreeWalker.Entry.Kind]]>([:])
        ParallelTreeWalker.walk(root.path, threads: 2) { directory, entries in
            seen.withLock { $0[directory] = entries.map(\.kind) }
            // Pede também o link e um caminho de fora: o walker recusa os dois.
            return entries.map { directory + "/" + $0.name } + ["/usr/bin"]
        }
        let visited = seen.withLock { $0 }
        XCTAssertNotNil(visited[root.path + "/real"])
        XCTAssertNil(visited[root.path + "/Some.app"])
        XCTAssertNil(visited[root.path + "/link"])
        XCTAssertNil(visited["/usr/bin"])
        XCTAssertTrue(visited[root.path]?.contains(.symlink) == true)
    }

    func testCancelledWalkStopsReadingFolders() throws {
        for index in 0 ..< 20 { try touch("d\(index)/e/file.txt") }
        let flag = CancellationFlag()
        flag.cancel()
        XCTAssertTrue(walkAll(cancellation: flag).dirs.isEmpty)
    }

    func testMissingRootVisitsNothing() {
        let called = Atomic<Bool>(false)
        ParallelTreeWalker.walk(root.path + "/missing", threads: 2) { _, _ in
            called.store(true, ordering: .relaxed)
            return []
        }
        XCTAssertFalse(called.load(ordering: .relaxed))
    }
}

/// O trabalho dos scans roda nas threads do `IOExecutor`, não no pool cooperativo.
final class IOExecutorTests: XCTestCase {
    private nonisolated static func currentQueueLabel() async -> String {
        String(cString: __dispatch_queue_get_label(nil))
    }

    func testWorkRunsOnTheExecutorQueue() async {
        let executor = IOExecutor(label: "test.io-executor", qos: .userInitiated)
        let label = await withTaskExecutorPreference(executor) { await Self.currentQueueLabel() }
        XCTAssertEqual(label, "test.io-executor")
    }

    func testManyBlockingJobsDoNotStarveEachOther() async {
        let executor = IOExecutor(label: "test.io-executor.parallel", qos: .userInitiated)
        let started = Date()
        // Mais trabalhos bloqueantes que núcleos: o GCD cria threads, o pool cooperativo não.
        let count = ProcessInfo.processInfo.activeProcessorCount * 3
        await withTaskExecutorPreference(executor) {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0 ..< count {
                    group.addTask { usleep(200_000) }
                }
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.6)
    }
}
