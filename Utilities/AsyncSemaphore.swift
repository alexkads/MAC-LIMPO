import Foundation
import Synchronization

/// Semáforo de contagem para `async/await`.
///
/// `DispatchSemaphore.wait()` bloqueia a thread, o que num contexto `async`
/// prende uma thread do pool cooperativo — exatamente o que causa a explosão de
/// threads que este tipo existe para evitar. Aqui `acquire()` *suspende* a
/// tarefa (via continuation) em vez de bloquear a thread, então limitar a
/// concorrência não custa threads presas.
///
/// `release()` é síncrono de propósito, para poder ser chamado de um `defer`
/// (que não permite `await`).
final class AsyncSemaphore: Sendable {
    private struct State {
        var permits: Int
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state: Mutex<State>

    init(value: Int) {
        precondition(value >= 0, "valor inicial do semáforo não pode ser negativo")
        state = Mutex(State(permits: value))
    }

    /// Toma um permit, suspendendo a tarefa se não houver nenhum livre.
    func acquire() async {
        // Todo o trabalho com o lock fica dentro deste closure, que
        // withCheckedContinuation invoca de forma síncrona — travar/destravar
        // um NSLock direto no corpo de uma função async é proibido (erro no
        // Swift 6). Se houver permit, a continuation é retomada aqui mesmo; caso
        // contrário fica na fila e é retomada por um release() futuro.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let granted = state.withLock { state in
                if state.permits > 0 {
                    state.permits -= 1
                    return true
                }
                state.waiters.append(continuation)
                return false
            }
            // Retoma fora do lock (evita reentrância sob lock).
            if granted { continuation.resume() }
        }
    }

    /// Devolve um permit. Se houver alguém esperando, entrega o permit direto a
    /// ela (retomando sua tarefa) em vez de incrementar a contagem.
    func release() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            if state.waiters.isEmpty {
                state.permits += 1
                return nil
            }
            return state.waiters.removeFirst()
        }
        next?.resume() // fora do lock
    }
}
