import Foundation

/// Caches de apps comuns, para a Lixeira. O índice do Mail (`Envelope Index`)
/// saiu da lista: é um arquivo do banco do Mail, o scan o contava e a limpeza
/// não conseguia apagá-lo, mas o somava como liberado.
final class AppCacheCleaningService: PathBasedCleaningService, @unchecked Sendable {
    init() {
        super.init(category: .appCache, targets: [
            ("Safari", "~/Library/Caches/com.apple.Safari"),
            ("Safari WebKit", "~/Library/Caches/com.apple.WebKit.WebContent"),
            ("Chrome", "~/Library/Caches/Google/Chrome"),
            ("Firefox", "~/Library/Caches/Firefox"),
            ("Spotify", "~/Library/Caches/com.spotify.client"),
            ("Adobe", "~/Library/Caches/Adobe"),
            ("Adobe", "~/Library/Caches/com.adobe.*")
        ].map { CleanTarget($0.1, label: $0.0, strategy: .removeContents) })
    }
}
