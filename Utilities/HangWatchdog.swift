import Foundation

/// Vigia de travamento da thread principal.
///
/// Uma thread própria (fora do GCD e do pool cooperativo, para não ser presa
/// pelo mesmo motivo que trava o app) manda um "ping" para a main queue a cada
/// `interval`. Se a resposta não chega em `threshold`, a thread principal está
/// presa: o vigia roda `/usr/bin/sample` no próprio processo e grava a pilha em
/// `~/Library/Logs/MAC-LIMPO/hang-<data>.txt`, uma vez por travamento. Quando a
/// main volta, registra quanto tempo ficou presa.
///
/// O macOS só guarda relatório de travamento de app com janela em primeiro plano
/// e, mesmo assim, apaga depois de poucos dias — para um app de barra de menus
/// que "às vezes" congela, não sobrava nada para investigar.
final class HangWatchdog: @unchecked Sendable {
    static let shared = HangWatchdog()

    /// Pasta dos relatórios.
    static let reportsDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/MAC-LIMPO", isDirectory: true)

    /// Relatórios mantidos; os mais antigos saem.
    static let maxReports = 10

    let interval: TimeInterval
    let threshold: TimeInterval
    private let sampleSeconds: Int
    private let lock = NSLock()
    private var lastPong = Date()
    private var started = false

    init(interval: TimeInterval = 0.5, threshold: TimeInterval = 2, sampleSeconds: Int = 3) {
        self.interval = interval
        self.threshold = threshold
        self.sampleSeconds = sampleSeconds
    }

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        started = true
        lastPong = Date()
        let thread = Thread { [weak self] in self?.run() }
        thread.name = "MAC-LIMPO.HangWatchdog"
        thread.qualityOfService = .utility
        thread.start()
    }

    private func pong() {
        lock.lock()
        lastPong = Date()
        lock.unlock()
    }

    private func secondsSinceLastPong() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return Date().timeIntervalSince(lastPong)
    }

    private func run() {
        var hangStart: Date?
        while true {
            DispatchQueue.main.async { [weak self] in self?.pong() }
            Thread.sleep(forTimeInterval: interval)

            let stalled = secondsSinceLastPong()
            if stalled >= threshold {
                if hangStart == nil {
                    let start = Date().addingTimeInterval(-stalled)
                    hangStart = start
                    let report = captureSample(startedAt: start)
                    logger.log(
                        "Thread principal travada há \(Int(stalled))s; amostra em \(report?.path ?? "(falhou)")",
                        level: .error
                    )
                }
            } else if let start = hangStart {
                hangStart = nil
                let total = Date().timeIntervalSince(start)
                logger.log(String(format: "Thread principal voltou depois de %.1fs travada", total), level: .warning)
            }
        }
    }

    /// Grava a pilha de todas as threads com o `sample` do macOS. Roda nesta
    /// thread (bloqueia só o vigia) e nunca na main.
    private func captureSample(startedAt start: Date) -> URL? {
        let directory = Self.reportsDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let file = directory.appendingPathComponent("hang-\(formatter.string(from: start)).txt")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        process.arguments = [
            String(ProcessInfo.processInfo.processIdentifier), String(sampleSeconds), "-mayDie", "-file", file.path
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }
        Self.pruneReports(in: directory, keeping: Self.maxReports)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// Mantém só os `keeping` relatórios mais recentes (o nome tem a data, então
    /// a ordem alfabética é a cronológica).
    static func pruneReports(in directory: URL, keeping: Int) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let reports = names.filter { $0.hasPrefix("hang-") && $0.hasSuffix(".txt") }.sorted()
        for name in reports.dropLast(keeping) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
