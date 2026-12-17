// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Cache do analysis server do Dart, usado pelo VS Code, Android Studio e
/// IntelliJ em projetos Flutter e Dart. Cresce a cada versão do SDK e é
/// reconstruído quando o projeto abre de novo. Os pacotes do pub ficam na
/// categoria pub Cache.
final class DartAnalysisCleaningService: PathBasedCleaningService, @unchecked Sendable {
    init() {
        super.init(category: .dartAnalysis, targets: [
            CleanTarget("~/.dartServer/.analysis-driver", label: "Dart analysis cache"),
            CleanTarget("~/.dartServer/.instrumentation", label: "Dart analysis logs")
        ])
    }
}
