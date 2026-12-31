// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation
import os

/// Executor de tarefas para trabalho de disco e de processos.
///
/// Os `scan()`/`clean()` das categorias são `async`, mas muitos fazem trabalho
/// síncrono no corpo: enumerar pastas, ler atributos, mover para o Lixo. No
/// pool cooperativo do Swift (uma thread por núcleo) isso prende threads que o
/// resto do app precisa para retomar depois de cada `await` — com oito scans
/// em paralelo o pool esgotava. Com `withTaskExecutorPreference(IOExecutor.shared)`
/// o código não isolado de um scan roda nas threads de uma fila concorrente do
/// GCD, que cria threads novas quando as atuais estão bloqueadas em I/O; o
/// pool cooperativo fica livre. Quantos scans rodam ao mesmo tempo continua
/// limitado por quem chama (`MenuBarViewModel`).
final class IOExecutor: TaskExecutor, @unchecked Sendable {
    static let shared = IOExecutor(label: "com.alexkads.MAC-LIMPO.io", qos: .userInitiated)

    private let queue: DispatchQueue

    init(label: String, qos: DispatchQoS) {
        queue = DispatchQueue(label: label, qos: qos, attributes: .concurrent)
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        queue.async { job.runSynchronously(on: executor) }
    }
}

/// Intervalos para o Instruments (instrumento "os_signpost" / Points of
/// Interest): um por scan e por limpeza de categoria, e um por medição do
/// `DirectorySizer`.
enum Signposts {
    static let cleaning = OSSignposter(subsystem: "com.alexkads.MAC-LIMPO", category: "Cleaning")
}

extension CleaningService {
    /// `scan` com o trabalho de disco fora do pool cooperativo.
    func scanOffPool(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        let state = Signposts.cleaning.beginInterval("scan", id: Signposts.cleaning.makeSignpostID(), "\(category.rawValue)")
        defer { Signposts.cleaning.endInterval("scan", state) }
        return await withTaskExecutorPreference(IOExecutor.shared) { await scan(progress: progress) }
    }

    /// `clean` com o trabalho de disco fora do pool cooperativo.
    func cleanOffPool() async -> CleaningResult {
        let state = Signposts.cleaning.beginInterval("clean", id: Signposts.cleaning.makeSignpostID(), "\(category.rawValue)")
        defer { Signposts.cleaning.endInterval("clean", state) }
        return await withTaskExecutorPreference(IOExecutor.shared) { await clean() }
    }

    /// Como `cleanOffPool()`; nas categorias de escolha, só os itens de `choices`.
    func cleanOffPool(choices: Set<String>) async -> CleaningResult {
        guard let service = self as? any ItemChoosingService else { return await cleanOffPool() }
        let state = Signposts.cleaning.beginInterval("clean", id: Signposts.cleaning.makeSignpostID(), "\(category.rawValue)")
        defer { Signposts.cleaning.endInterval("clean", state) }
        return await withTaskExecutorPreference(IOExecutor.shared) { await service.clean(only: choices) }
    }
}
