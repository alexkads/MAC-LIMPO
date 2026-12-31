import Foundation

/// Caches de apps criativos (Affinity, Figma, Adobe, Blender), para a Lixeira.
/// Os Group Containers do Affinity e do CCLibrary ficam de fora: guardam dados
/// dos apps, não cache — o scan os contava e a limpeza nunca os tocava.
final class CreativeAppsCleaningService: PathBasedCleaningService, @unchecked Sendable {
    init() {
        let caches: [(label: String, paths: [String])] = [
            ("Affinity", [
                "~/Library/Application Support/Affinity/Photo/1.0/temp",
                "~/Library/Application Support/Affinity/Designer/1.0/temp",
                "~/Library/Application Support/Affinity/Publisher/1.0/temp",
                "~/Library/Caches/com.seriflabs.affinitydesigner",
                "~/Library/Caches/com.seriflabs.affinityphoto",
                "~/Library/Caches/com.seriflabs.affinitypublisher"
            ]),
            ("Figma", [
                "~/Library/Caches/com.figma.Desktop",
                "~/Library/Application Support/Figma/Cache",
                "~/Library/Application Support/Figma/GPUCache"
            ]),
            ("Adobe", [
                // Só dados de analytics e logs.
                "~/Library/Group Containers/JQ525L2MZD.com.adobe.GrowthSDK",
                "~/Library/Group Containers/Adobe-Hub-App/Logs"
            ]),
            ("Blender", [
                "~/Library/Caches/Blender",
                "~/Library/Application Support/Blender/cache"
            ])
        ]
        super.init(category: .creativeApps, targets: caches.flatMap { group in
            group.paths.map { CleanTarget($0, label: group.label, strategy: .removeContents) }
        })
    }
}
