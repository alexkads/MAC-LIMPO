import Foundation

/// Limpa cache e arquivos temporários do Slack. O "Local Storage" fica: é o login.
final class SlackCacheCleaningService: PathBasedCleaningService, @unchecked Sendable {
    init() {
        super.init(category: .slackCache, targets: [
            CleanTarget("~/Library/Application Support/Slack/Cache"),
            CleanTarget("~/Library/Application Support/Slack/Code Cache"),
            CleanTarget("~/Library/Application Support/Slack/Service Worker/CacheStorage"),
            CleanTarget("~/Library/Caches/com.tinyspeck.slackmacgap"),
            CleanTarget("~/Library/Caches/com.tinyspeck.slackmacgap.ShipIt")
        ])
    }
}
