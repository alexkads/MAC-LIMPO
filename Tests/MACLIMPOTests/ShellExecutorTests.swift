import XCTest
@testable import MAC_LIMPO

final class ShellExecutorTests: XCTestCase {
    private let shell = ShellExecutor.shared

    func testBasicOutputAndExitCode() {
        let r = shell.execute("echo hello")
        XCTAssertEqual(r.output.trimmingCharacters(in: .whitespacesAndNewlines), "hello")
        XCTAssertEqual(r.exitCode, 0)
    }

    func testNonZeroExitCodeIsPropagated() {
        let r = shell.execute("exit 3")
        XCTAssertEqual(r.exitCode, 3)
    }

    /// Regressão do deadlock: saída > 64KB (buffer do pipe) não pode travar.
    func testLargeOutputDoesNotDeadlock() {
        let r = shell.execute("head -c 300000 /dev/zero | base64", timeout: 30)
        XCTAssertEqual(r.exitCode, 0)
        XCTAssertGreaterThan(r.output.count, 300_000, "saída grande deve ser lida por completo")
    }

    func testTimeoutTerminatesAndReports() {
        let r = shell.execute("sleep 5", timeout: 1)
        XCTAssertEqual(r.exitCode, -1)
        XCTAssertTrue(r.error.contains("timed out"))
    }

    /// Processo que ignora SIGTERM não pode prender o chamador (nem o slot do
    /// `duGate`): após o prazo de graça vem SIGKILL e, no pior caso, abandona-se a leitura.
    func testTimeoutReturnsEvenWhenProcessIgnoresSigterm() {
        let started = Date()
        let r = shell.execute("trap '' TERM; sleep 20", timeout: 1)
        XCTAssertEqual(r.exitCode, -1)
        XCTAssertLessThan(
            Date().timeIntervalSince(started),
            1 + 2 * ShellExecutor.terminateGrace + 2,
            "deve voltar logo após timeout + graça"
        )
    }

    /// Cancelar encerra o processo logo, sem esperar o timeout (que no `du`
    /// chega a minutos).
    func testCancellationTerminatesBeforeTimeout() {
        let flag = CancellationFlag()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { flag.cancel() }
        let started = Date()
        let r = shell.run("/bin/sleep", ["20"], timeout: 60, cancellation: flag)
        XCTAssertEqual(r.exitCode, -1)
        XCTAssertEqual(r.error, ShellExecutor.cancelledMessage)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testAlreadyCancelledDoesNotLaunch() {
        let flag = CancellationFlag()
        flag.cancel()
        let r = shell.run("/bin/echo", ["hello"], cancellation: flag)
        XCTAssertEqual(r.exitCode, -1)
        XCTAssertEqual(r.output, "")
    }

    func testCheckCommandExists() {
        XCTAssertTrue(shell.checkCommandExists("ls"))
        XCTAssertFalse(shell.checkCommandExists("definitely-not-a-real-command-xyz"))
    }
    func testWorkingDirectoryAndEnvironmentAreLocalToTheChild() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shell path '\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = FileManager.default.currentDirectoryPath
        let result = shell.run("/bin/pwd", [], workingDirectory: directory)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(URL(fileURLWithPath: result.output.trimmingCharacters(in: .whitespacesAndNewlines)).resolvingSymlinksInPath().path,
                       directory.resolvingSymlinksInPath().path)
        let environment = shell.run("/usr/bin/printenv", ["MACLIMPO_SHELL_TEST"], environment: ["MACLIMPO_SHELL_TEST": "child only"])
        XCTAssertEqual(environment.output.trimmingCharacters(in: .whitespacesAndNewlines), "child only")
        XCTAssertNil(ProcessInfo.processInfo.environment["MACLIMPO_SHELL_TEST"])
        XCTAssertEqual(FileManager.default.currentDirectoryPath, original)
    }

}
