// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Kotlin/Native (Kotlin Multiplatform): o Gradle baixa para `~/.konan` um
/// compilador por versão do Kotlin (`kotlin-native-prebuilt-*`), o LLVM e os
/// sysroots em `dependencies` e as bibliotecas pré-compiladas em `cache` — vários
/// GB que se acumulam a cada atualização do plugin. Tudo volta no próximo build
/// de KMP. Só sai o que ficou 30 dias sem uso: a versão do projeto em andamento
/// fica. Os logs do daemon do Kotlin saem depois de 7 dias.
final class KotlinNativeCleaningService: PathBasedCleaningService, @unchecked Sendable {
    init() {
        super.init(category: .kotlinNative, targets: [
            CleanTarget("~/.konan", label: "Kotlin/Native toolchains", strategy: .removeContents, olderThanDays: 30),
            CleanTarget(
                "~/Library/Application Support/kotlin/daemon",
                label: "Kotlin daemon logs",
                strategy: .removeContents,
                olderThanDays: 7
            )
        ])
    }
}
