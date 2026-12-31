// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation
import Synchronization

// Os clientes MCP desistem de uma chamada depois de um tempo (60 s em vários).
// Medir tudo ou limpar um cache grande passa disso, então o trabalho longo fica
// num quadro do servidor: a chamada responde dentro do limite com o que ficou
// pronto, o resto continua em segundo plano e a chamada seguinte pega o
// resultado em vez de começar de novo.

/// Medições por categoria, em andamento e prontas.
final class ScanBoard: @unchecked Sendable {
    typealias Scanner = @Sendable (CleaningCategory) async -> ScanResult?

    static let shared = ScanBoard { category in
        await CleaningServiceRegistry.shared.services[category]?.scanOffPool(progress: nil)
    }

    /// Por quanto tempo um resultado que ninguém buscou fica guardado.
    static let leftoverLifetime: TimeInterval = 600

    private struct Ready {
        let result: ScanResult
        let finished: Date
        var delivered = false
    }

    private struct State {
        var running: Set<CleaningCategory> = []
        var ready: [CleaningCategory: Ready] = [:]
    }

    private let state = Mutex(State())
    private let scanner: Scanner

    init(scanner: @escaping Scanner) {
        self.scanner = scanner
    }

    /// Mede `categories` e espera até `budget` segundos. `pending` são as que
    /// ainda estão medindo: chamar de novo com elas devolve o que ficou pronto.
    func results(for categories: [CleaningCategory], budget: TimeInterval)
        async -> (done: [CleaningCategory: ScanResult], pending: [CleaningCategory]) {
        let started = Date()
        let toStart: [CleaningCategory] = state.withLock { state in
            let expired = started.addingTimeInterval(-Self.leftoverLifetime)
            // Fica o que ninguém buscou ainda; o que já foi entregue mede de novo.
            state.ready = state.ready.filter { !$0.value.delivered && $0.value.finished > expired }
            let fresh = categories.filter { state.ready[$0] == nil && !state.running.contains($0) }
            state.running.formUnion(fresh)
            return fresh
        }
        for category in toStart {
            Task.detached { [self] in
                let result = await scanner(category)
                state.withLock { state in
                    state.running.remove(category)
                    if let result { state.ready[category] = Ready(result: result, finished: Date()) }
                }
            }
        }

        var done: [CleaningCategory: ScanResult] = [:]
        var pending = categories
        var reported = -1
        let deadline = started.addingTimeInterval(budget)
        while true {
            pending = state.withLock { state in
                for category in categories where done[category] == nil {
                    // Outra chamada pode ter buscado primeiro: vale se foi medido durante esta.
                    guard let ready = state.ready[category], !ready.delivered || ready.finished >= started else { continue }
                    done[category] = ready.result
                    state.ready[category]?.delivered = true
                }
                return categories.filter { done[$0] == nil && state.running.contains($0) }
            }
            if done.count != reported {
                reported = done.count
                MCPServer.progress?(done.count, categories.count, "\(done.count)/\(categories.count)")
            }
            if pending.isEmpty || Date() >= deadline || Task.isCancelled { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return (done, pending)
    }
}

/// A limpeza pedida por um agente: uma por vez, e retomável.
final class CleanBoard: @unchecked Sendable {
    typealias Cleaner = @Sendable (CleaningCategory) async -> CleaningResult?

    static let shared = CleanBoard(
        cleaner: { await CleaningServiceRegistry.shared.services[$0]?.cleanOffPool() },
        onFinish: { MCPServer.announceCleaned($0.map(\.rawValue)) }
    )

    enum Outcome {
        /// Terminou: os resultados na ordem pedida.
        case finished([CleaningResult])
        /// Passou do limite: o que já terminou e o que ainda está limpando.
        case running(done: [CleaningResult], pending: [CleaningCategory])
        /// Há outra limpeza em andamento, com outras categorias.
        case busy([CleaningCategory])
    }

    private struct Run {
        let id: Int
        let categories: [CleaningCategory]
        var results: [CleaningCategory: CleaningResult] = [:]
        var finished: Date?
        var delivered = false
    }

    private struct State {
        var run: Run?
        var nextID = 1
    }

    private let state = Mutex(State())
    private let cleaner: Cleaner
    private let onFinish: @Sendable ([CleaningCategory]) -> Void

    init(cleaner: @escaping Cleaner, onFinish: @escaping @Sendable ([CleaningCategory]) -> Void = { _ in }) {
        self.cleaner = cleaner
        self.onFinish = onFinish
    }

    /// Há uma limpeza rodando (mesmo sem ninguém esperando por ela)?
    var isBusy: Bool {
        state.withLock { $0.run.map { $0.finished == nil } ?? false }
    }

    /// Limpa `categories`, uma por vez, e espera até `budget` segundos. Repetir
    /// a chamada com as mesmas categorias retoma a limpeza em andamento, ou
    /// entrega a que terminou sem ninguém buscar — nunca começa outra igual.
    func clean(_ categories: [CleaningCategory], budget: TimeInterval) async -> Outcome {
        enum Start {
            case attach(Int)
            case begin(Int)
            case busy([CleaningCategory])
        }
        let now = Date()
        let start: Start = state.withLock { state in
            if let run = state.run {
                let same = Set(run.categories) == Set(categories)
                if run.finished == nil { return same ? .attach(run.id) : .busy(run.categories) }
                let leftover = !run.delivered && now.timeIntervalSince(run.finished ?? now) < ScanBoard.leftoverLifetime
                if same, leftover { return .attach(run.id) }
            }
            let id = state.nextID
            state.nextID += 1
            state.run = Run(id: id, categories: categories)
            return .begin(id)
        }

        let id: Int
        switch start {
        case let .busy(others):
            return .busy(others)
        case let .attach(running):
            id = running
        case let .begin(new):
            id = new
            Task.detached { [self] in
                // Uma categoria por vez, como no popover: duas limpezas
                // paralelas disputariam os mesmos caminhos.
                await MCPServer.destructiveGate.acquire()
                defer { MCPServer.destructiveGate.release() }
                for category in categories {
                    guard let result = await cleaner(category) else { continue }
                    state.withLock { state in
                        if state.run?.id == new { state.run?.results[category] = result }
                    }
                }
                state.withLock { state in
                    if state.run?.id == new { state.run?.finished = Date() }
                }
                onFinish(categories)
            }
        }

        let deadline = now.addingTimeInterval(budget)
        var reported = -1
        while true {
            let snapshot: Run? = state.withLock { state in
                guard state.run?.id == id else { return nil }
                if state.run?.finished != nil { state.run?.delivered = true }
                return state.run
            }
            // Outra limpeza tomou o lugar: esta já tinha sido entregue.
            guard let run = snapshot else { return .finished([]) }
            let done = run.categories.compactMap { run.results[$0] }
            if run.finished != nil { return .finished(done) }
            if done.count != reported {
                reported = done.count
                MCPServer.progress?(done.count, run.categories.count, "\(done.count)/\(run.categories.count)")
            }
            if Date() >= deadline || Task.isCancelled {
                return .running(done: done, pending: run.categories.filter { run.results[$0] == nil })
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}
