import Foundation

/// Remove os browsers baixados pelo Playwright. As pastas `mcp-*` ficam: são
/// perfis logados do Playwright MCP.
final class PlaywrightCleaningService: PathBasedCleaningService, @unchecked Sendable {
    init() {
        super.init(category: .playwright, targets: [
            CleanTarget("~/Library/Caches/ms-playwright-go")
        ] + ["chrom*", "firefox*", "webkit*", "ffmpeg*", "msedge*"].map {
            CleanTarget("~/Library/Caches/ms-playwright/\($0)", label: "Playwright \($0)")
        })
    }
}
