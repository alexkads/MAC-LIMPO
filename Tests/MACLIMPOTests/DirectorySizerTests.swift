import XCTest
@testable import MAC_LIMPO

/// O medidor no processo conta o mesmo que o `du -sk` que ele substituiu.
final class DirectorySizerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sizer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ relative: String, bytes: Int) throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: bytes).write(to: url)
    }

    private func du(_ path: String) -> Int64 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        process.arguments = ["-sk", path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try? process.run()
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (Int64(output.split(separator: "\t").first ?? "0") ?? 0) * 1024
    }

    /// Árvore com várias pastas e níveis: o total bate com o `du -sk`.
    func testMatchesDuOnANestedTree() async throws {
        for index in 0 ..< 40 {
            try write("level\(index % 5)/sub\(index % 7)/deeper/file\(index).bin", bytes: 1000 + index * 3000)
        }
        let measured = await DirectorySizer.shared.sizes(of: [root.path])[root.path] ?? 0
        let expected = du(root.path)
        // O `du` também soma os blocos das próprias pastas (no APFS, quase nada).
        XCTAssertEqual(Double(measured), Double(expected), accuracy: Double(expected) * 0.02 + 64 * 1024)
        XCTAssertGreaterThan(measured, 0)
    }

    /// Hard link conta uma vez; link simbólico não é seguido.
    func testHardLinksCountOnceAndSymlinksAreNotFollowed() async throws {
        try write("a/big.bin", bytes: 1 << 20)
        try FileManager.default.linkItem(at: root.appendingPathComponent("a/big.bin"),
                                         to: root.appendingPathComponent("a/big-link.bin"))
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("sizer-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try Data(repeating: 1, count: 4 << 20).write(to: outside.appendingPathComponent("huge.bin"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("a/outside"), withDestinationURL: outside)

        let measured = await DirectorySizer.shared.sizes(of: [root.path])[root.path] ?? 0
        XCTAssertGreaterThanOrEqual(measured, 1 << 20)
        XCTAssertLessThan(measured, 2 << 20)
    }

    /// Várias raízes de uma vez, um arquivo como raiz, e as que não existem
    /// ficam de fora.
    func testSeveralRootsFilesAndMissing() async throws {
        try write("one/x.bin", bytes: 200_000)
        try write("two/y.bin", bytes: 400_000)
        try write("single.bin", bytes: 100_000)
        let one = root.appendingPathComponent("one").path
        let two = root.appendingPathComponent("two").path
        let file = root.appendingPathComponent("single.bin").path
        let missing = root.appendingPathComponent("nope").path

        let sizes = await DirectorySizer.shared.sizes(of: [one, two, file, missing])
        XCTAssertEqual(Set(sizes.keys), [one, two, file])
        XCTAssertGreaterThanOrEqual(sizes[one] ?? 0, 200_000)
        XCTAssertGreaterThanOrEqual(sizes[two] ?? 0, 400_000)
        XCTAssertGreaterThanOrEqual(sizes[file] ?? 0, 100_000)
        XCTAssertLessThan(sizes[one] ?? 0, sizes[two] ?? 0)
    }

    /// Medições simultâneas (como as categorias na primeira verificação)
    /// dividem os mesmos workers e cada uma recebe só o que é seu.
    func testConcurrentRequestsShareWorkersWithoutMixingTotals() async throws {
        for index in 0 ..< 12 {
            try write("r\(index)/data.bin", bytes: (index + 1) * 50_000)
        }
        let paths = (0 ..< 12).map { root.appendingPathComponent("r\($0)").path }
        let results = await withTaskGroup(of: (Int, Int64).self) { group in
            for (index, path) in paths.enumerated() {
                group.addTask { (index, await DirectorySizer.shared.sizes(of: [path])[path] ?? 0) }
            }
            var collected: [Int: Int64] = [:]
            for await (index, size) in group { collected[index] = size }
            return collected
        }
        for index in 0 ..< 12 {
            XCTAssertGreaterThanOrEqual(results[index] ?? 0, Int64((index + 1) * 50_000))
            XCTAssertLessThan(results[index] ?? 0, Int64((index + 1) * 50_000 + 64 * 1024))
        }
    }

    /// Cancelada antes de começar: devolve vazio sem ler.
    func testCancelledFlagReturnsEmpty() {
        let flag = CancellationFlag()
        flag.cancel()
        XCTAssertTrue(DirectorySizer.shared.sizesBlocking(of: [root.path], cancellation: flag).isEmpty)
    }

    /// Os workers são do tamanho que o ScanTuning manda, nunca do pool cooperativo.
    func testWorkerCountFollowsScanTuning() {
        let tuning = ScanTuning.recommended(for: NSHomeDirectory())
        XCTAssertEqual(DirectorySizer.shared.workerCount, tuning.threads)
        XCTAssertEqual(DirectorySizer(tuning: ScanTuning(threads: 2, bufferSize: 64 * 1024)).workerCount, 2)
    }
}
