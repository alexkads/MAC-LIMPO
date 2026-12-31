import Foundation

/// Limpa caches de ferramentas de IA (Claude, Antigravity, Trae, Cursor, Copilot,
/// Codeium, Tabnine, Amazon Q). Remove o conteúdo, preservando as pastas. Só
/// pastas de cache: as de dados guardam login, conversas, regras e, no Claude,
/// o disco da máquina virtual com as sessões.
final class AIToolsCleaningService: PathBasedCleaningService, @unchecked Sendable {
    init() {
        super.init(category: .aiTools, targets: [
            // Claude
            CleanTarget("~/Library/Application Support/Claude/Cache", label: "Claude Cache", strategy: .removeContents),
            CleanTarget(
                "~/Library/Application Support/Claude/Code Cache",
                label: "Claude Code Cache",
                strategy: .removeContents
            ),
            CleanTarget(
                "~/Library/Application Support/Claude/GPUCache",
                label: "Claude GPUCache",
                strategy: .removeContents
            ),
            CleanTarget(
                "~/Library/Caches/com.anthropic.claudefordesktop",
                label: "Claude cache",
                strategy: .removeContents
            ),
            // Antigravity (Gemini)
            CleanTarget(
                "~/Library/Application Support/Antigravity/Cache",
                label: "Antigravity Cache",
                strategy: .removeContents
            ),
            CleanTarget(
                "~/Library/Application Support/Antigravity/CachedData",
                label: "Antigravity CachedData",
                strategy: .removeContents
            ),
            CleanTarget(
                "~/Library/Application Support/Antigravity/Code Cache",
                label: "Antigravity Code Cache",
                strategy: .removeContents
            ),
            CleanTarget(
                "~/Library/Application Support/Antigravity/GPUCache",
                label: "Antigravity GPUCache",
                strategy: .removeContents
            ),
            CleanTarget(
                "~/Library/Caches/com.google.antigravity",
                label: "Antigravity cache",
                strategy: .removeContents
            ),
            CleanTarget(
                "~/Library/Caches/antigravity-updater",
                label: "Antigravity updater",
                strategy: .removeContents
            ),
            // Trae
            CleanTarget("~/Library/Application Support/Trae/Cache", label: "Trae Cache", strategy: .removeContents),
            CleanTarget(
                "~/Library/Application Support/Trae/CachedData",
                label: "Trae CachedData",
                strategy: .removeContents
            ),
            CleanTarget(
                "~/Library/Application Support/Trae/CachedExtensionVSIXs",
                label: "Trae Extensions",
                strategy: .removeContents
            ),
            CleanTarget(
                "~/Library/Application Support/Trae/Code Cache",
                label: "Trae Code Cache",
                strategy: .removeContents
            ),
            CleanTarget(
                "~/Library/Application Support/Trae/GPUCache",
                label: "Trae GPUCache",
                strategy: .removeContents
            ),
            CleanTarget("~/Library/Application Support/Trae/logs", label: "Trae logs", strategy: .removeContents),
            // Cursor AI
            CleanTarget(
                "~/Library/Application Support/Cursor/CachedData",
                label: "Cursor CachedData",
                strategy: .removeContents
            ),
            CleanTarget("~/Library/Application Support/Cursor/Cache", label: "Cursor Cache", strategy: .removeContents),
            CleanTarget(
                "~/Library/Application Support/Cursor/Code Cache",
                label: "Cursor Code Cache",
                strategy: .removeContents
            ),
            CleanTarget(
                "~/Library/Application Support/Cursor/GPUCache",
                label: "Cursor GPUCache",
                strategy: .removeContents
            ),
            CleanTarget("~/Library/Application Support/Cursor/logs", label: "Cursor logs", strategy: .removeContents),
            // GitHub Copilot
            CleanTarget("~/Library/Caches/com.github.Copilot", label: "Copilot cache", strategy: .removeContents),
            // Codeium
            CleanTarget("~/Library/Caches/codeium", label: "Codeium cache", strategy: .removeContents),
            // Tabnine
            CleanTarget("~/Library/Caches/com.tabnine.TabNine", label: "Tabnine cache", strategy: .removeContents),
            // Continue (índice de código regenerado ao abrir o editor)
            CleanTarget("~/.continue/index", label: "Continue index", strategy: .removeContents),
            // Amazon Q
            CleanTarget("~/Library/Caches/com.amazon.codewhisperer", label: "Amazon Q cache", strategy: .removeContents)
        ])
    }
}
