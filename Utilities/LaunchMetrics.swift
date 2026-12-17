// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Darwin
import Foundation

/// Medição de abertura e da primeira verificação, para comparar antes/depois.
///
/// Com `MACLIMPO_MEASURE=<arquivo.json>` o app grava, ao fim da primeira
/// verificação do popover, quanto tempo levou desde o início do processo até
/// (1) o fim do `applicationDidFinishLaunching`, (2) o primeiro resultado de
/// categoria e (3) a verificação completa, mais quanto a thread principal ficou
/// presa nesse intervalo (uma thread própria manda um ping a cada 10 ms e mede
/// a resposta). Depois o app sai — dá para rodar em série num script.
final class LaunchMetrics: @unchecked Sendable {
    static let shared = LaunchMetrics()
    /// A janela fora da tela da medição (mantida viva até o fim).
    @MainActor static var window: AnyObject?

    /// Arquivo de saída; `nil` = medição desligada (uso normal, custo zero).
    let output: String? = ProcessInfo.processInfo.environment["MACLIMPO_MEASURE"]
    var isEnabled: Bool { output != nil }

    private let lock = NSLock()
    private var marks: [String: Double] = [:]
    private var stalls: [Double] = []
    private var durations: [String: Double] = [:]
    private var running = false

    /// Início do processo (kernel), em segundos desde 1970.
    static let processStart: Double = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date().timeIntervalSince1970 }
        let start = info.kp_proc.p_un.__p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    }()

    /// Liga o medidor da thread principal.
    func start() {
        guard isEnabled else { return }
        _ = Self.processStart
        lock.lock()
        running = true
        lock.unlock()
        let thread = Thread { [weak self] in self?.watchMainThread() }
        thread.name = "MAC-LIMPO.LaunchMetrics"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Marca um momento (só o primeiro de cada nome vale).
    func mark(_ name: String) {
        guard isEnabled else { return }
        let elapsed = Date().timeIntervalSince1970 - Self.processStart
        lock.lock()
        if marks[name] == nil { marks[name] = elapsed }
        lock.unlock()
    }

    /// Quanto uma etapa (o scan de uma categoria) levou.
    func record(_ name: String, seconds: Double) {
        guard isEnabled else { return }
        lock.lock()
        durations[name] = max(durations[name] ?? 0, seconds)
        lock.unlock()
    }

    /// A primeira verificação terminou; com o popover já mostrado, grava.
    func firstScanFinished() {
        mark("firstScanDone")
        finishIfReady()
    }

    /// O popover foi mostrado; com a verificação já pronta, grava.
    func popoverShown() {
        mark("popoverShown")
        finishIfReady()
    }

    private func finishIfReady() {
        lock.lock()
        let ready = marks["firstScanDone"] != nil && marks["popoverShown"] != nil
        lock.unlock()
        if ready { finish() }
    }

    /// Grava o JSON e encerra o app.
    private func finish() {
        guard let output else { return }
        lock.lock()
        // Do clique até a lista completa (0 = já estava pronta ao abrir).
        if let shown = marks["popoverShown"], let done = marks["firstScanDone"] {
            marks["openToReady"] = max(0, done - shown)
        }
        running = false
        let sorted = stalls.sorted()
        var report: [String: Any] = marks.mapValues { ($0 * 1000).rounded() / 1000 }
        report["mainThreadMaxStallMs"] = ((sorted.last ?? 0) * 1000).rounded()
        report["mainThreadStallsOver50ms"] = sorted.filter { $0 > 0.05 }.count
        report["mainThreadStallsOver250ms"] = sorted.filter { $0 > 0.25 }.count
        // CPU do processo (todas as threads) e de processos filhos já
        // encerrados (`du`, `cargo`…): dividido pelo tempo até o fim da primeira
        // verificação dá quantos núcleos foram usados em média.
        var own = rusage(), children = rusage()
        getrusage(RUSAGE_SELF, &own)
        getrusage(RUSAGE_CHILDREN, &children)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        let cpu = seconds(own.ru_utime) + seconds(own.ru_stime)
        let childCPU = seconds(children.ru_utime) + seconds(children.ru_stime)
        let wall = marks["firstScanDone"] ?? 1
        report["cpuSecondsApp"] = (cpu * 10).rounded() / 10
        report["cpuSecondsChildProcesses"] = (childCPU * 10).rounded() / 10
        report["averageCoresBusy"] = ((cpu + childCPU) / max(wall, 0.001) * 100).rounded() / 100
        report["slowestScans"] = durations.sorted { $0.value > $1.value }.prefix(12)
            .map { "\($0.key): \(String(format: "%.1f", $0.value))s" }
        report["mainThreadBlockedSeconds"] = (sorted.filter { $0 > 0.05 }.reduce(0, +) * 1000).rounded() / 1000
        lock.unlock()
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: output))
        }
        exit(0)
    }

    private func watchMainThread() {
        while true {
            lock.lock()
            let keepGoing = running
            lock.unlock()
            guard keepGoing else { return }
            let sent = DispatchTime.now().uptimeNanoseconds
            let answered = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { answered.signal() }
            answered.wait()
            let latency = Double(DispatchTime.now().uptimeNanoseconds - sent) / 1_000_000_000
            lock.lock()
            stalls.append(latency)
            lock.unlock()
            Thread.sleep(forTimeInterval: 0.01)
        }
    }
}
