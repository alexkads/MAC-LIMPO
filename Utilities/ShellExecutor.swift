import Foundation

class ShellExecutor: @unchecked Sendable {
    private final class DataBox: @unchecked Sendable {
        var value = Data()
    }

    static let shared = ShellExecutor()

    /// Tempo que o processo tem para encerrar (e fechar os pipes) depois de um
    /// timeout, antes do SIGKILL e, por fim, de abandonarmos a espera.
    static let terminateGrace: TimeInterval = 2

    /// De quanto em quanto tempo a espera confere o cancelamento.
    static let cancellationPollInterval: TimeInterval = 0.25

    /// Mensagem de erro quando o processo é encerrado por cancelamento.
    static let cancelledMessage = "Command cancelled"

    /// Executa um comando via `zsh -c`. Conveniente para pipelines, mas NÃO
    /// interpole paths do usuário aqui (aspas/espaços quebram); use `run(_:_:)`.
    @available(*, noasync, message: "Bloqueia a thread; use await executeAsync(_:timeout:)")
    @discardableResult
    func execute(
        _ command: String,
        requiresSudo _: Bool = false,
        timeout: TimeInterval = 60
    ) -> (output: String, error: String, exitCode: Int32) {
        run("/bin/zsh", ["-c", command], timeout: timeout)
    }

    /// Executa um binário diretamente com argumentos, sem passar por um shell.
    /// Seguro para paths arbitrários (não há interpolação/escaping a acertar).
    /// O `PATH` é o do `ToolPaths` (shell de login + gerenciadores de versão).
    @available(*, noasync, message: "Bloqueia a thread; use await runAsync(_:_:...)")
    @discardableResult
    func run(
        _ launchPath: String,
        _ arguments: [String],
        timeout: TimeInterval = 60,
        cancellation: CancellationFlag? = nil,
        workingDirectory: URL? = nil,
        environment: [String: String] = [:]
    ) -> (output: String, error: String, exitCode: Int32) {
        if cancellation?.isCancelled == true {
            return ("", Self.cancelledMessage, -1)
        }
        let path = ToolPaths.shared.path
        return runRaw(launchPath, arguments, timeout: timeout, cancellation: cancellation,
                      workingDirectory: workingDirectory, environment: ["PATH": path].merging(environment) { _, given in given })
    }

    /// Como `run`, mas só com o ambiente do processo mais `environment` — usado
    /// pelo próprio `ToolPaths` para ler o shell de login sem recursão.
    func runRaw(
        _ launchPath: String,
        _ arguments: [String],
        timeout: TimeInterval = 60,
        cancellation: CancellationFlag? = nil,
        workingDirectory: URL? = nil,
        environment: [String: String] = [:]
    ) -> (output: String, error: String, exitCode: Int32) {
        if cancellation?.isCancelled == true {
            return ("", Self.cancelledMessage, -1)
        }
        let task = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()

        task.standardOutput = outputPipe
        task.standardError = errorPipe
        task.arguments = arguments
        task.launchPath = launchPath
        task.standardInput = nil
        task.currentDirectoryURL = workingDirectory

        var env = ProcessInfo.processInfo.environment
        env.merge(environment, uniquingKeysWith: { _, override in override })
        task.environment = env

        // Sinaliza quando o processo termina (sem busy-wait com Thread.sleep).
        let exitSemaphore = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in exitSemaphore.signal() }

        // Drena os pipes em threads separadas. Ler só depois de o processo sair
        // (código antigo) trava se a saída passar de ~64KB e encher o buffer do
        // pipe enquanto o processo ainda escreve.
        let outputData = DataBox()
        let errorData = DataBox()
        let ioGroup = DispatchGroup()
        let ioQueue = DispatchQueue(label: "com.maclimpo.shell.io", attributes: .concurrent)
        ioQueue.async(group: ioGroup) { outputData.value = outputPipe.fileHandleForReading.readDataToEndOfFile() }
        ioQueue.async(group: ioGroup) { errorData.value = errorPipe.fileHandleForReading.readDataToEndOfFile() }

        do {
            try task.run()
        } catch {
            return ("", error.localizedDescription, -1)
        }

        // Espera o término respeitando o timeout e, se houver, o cancelamento —
        // em fatias curtas, para um scan cancelado não deixar o `du` rodando
        // até o fim do timeout (que chega a minutos).
        let deadline = DispatchTime.now() + timeout
        var stopReason: String?
        while true {
            let slice = min(deadline, .now() + Self.cancellationPollInterval)
            if exitSemaphore.wait(timeout: slice) == .success { break }
            if cancellation?.isCancelled == true {
                stopReason = Self.cancelledMessage
                break
            }
            if DispatchTime.now() >= deadline {
                stopReason = "Command timed out after \(timeout) seconds"
                break
            }
        }

        if let stopReason {
            task.terminate()
            // Os pipes normalmente fecham no terminate. Se o processo ignorar o
            // SIGTERM (ou um filho herdar o pipe), um `ioGroup.wait()` sem prazo
            // prendia esta thread — e o slot do `duGate` — para sempre.
            if ioGroup.wait(timeout: .now() + Self.terminateGrace) == .timedOut {
                kill(task.processIdentifier, SIGKILL)
                // Se ainda assim não fechar (processo preso em I/O), abandona as
                // leituras em vez de bloquear o chamador.
                _ = ioGroup.wait(timeout: .now() + Self.terminateGrace)
            }
            return ("", stopReason, -1)
        }

        ioGroup.wait() // garante leitura completa da saída antes de retornar
        let output = String(data: outputData.value, encoding: .utf8) ?? ""
        let error = String(data: errorData.value, encoding: .utf8) ?? ""
        return (output, error, task.terminationStatus)
    }

    /// `run` sem prender uma thread do pool cooperativo: o processo é esperado
    /// numa thread do GCD (o `run` bloqueia até ele sair) e a tarefa fica
    /// suspensa. Cancelar a `Task` encerra o processo.
    func runAsync(
        _ launchPath: String,
        _ arguments: [String],
        timeout: TimeInterval = 60,
        workingDirectory: URL? = nil,
        environment: [String: String] = [:],
        qos: DispatchQoS.QoSClass = .userInitiated
    ) async -> (output: String, error: String, exitCode: Int32) {
        await runBlockingCancellable(qos: qos) { flag in
            self.run(launchPath, arguments, timeout: timeout, cancellation: flag,
                     workingDirectory: workingDirectory, environment: environment)
        }
    }

    /// `execute` (via `zsh -c`) sem prender uma thread do pool cooperativo.
    @discardableResult
    func executeAsync(_ command: String, timeout: TimeInterval = 60) async -> (output: String, error: String, exitCode: Int32) {
        await runAsync("/bin/zsh", ["-c", command], timeout: timeout)
    }

    func checkCommandExists(_ command: String) -> Bool {
        ToolPaths.shared.which(command) != nil
    }
}
