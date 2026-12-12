@testable import MAC_LIMPO
import XCTest

final class HangWatchdogTests: XCTestCase {
    func testPruneKeepsOnlyTheNewestReports() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("hang-watchdog-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let names = (1 ... 5).map { "hang-2026-12-0\($0)-120000.txt" } + ["other.log"]
        for name in names {
            try Data().write(to: directory.appendingPathComponent(name))
        }

        HangWatchdog.pruneReports(in: directory, keeping: 2)

        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        XCTAssertEqual(left, ["hang-2026-12-04-120000.txt", "hang-2026-12-05-120000.txt", "other.log"])
    }
}
