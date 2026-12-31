import Foundation

/// Limpa caches regeneráveis do perfil do Chrome (Service Worker CacheStorage,
/// Code Cache, GPU caches) e, no modo agressivo, os modelos de IA. Não toca em
/// histórico, senhas, extensões ou favoritos — só dados recriados pelo uso.
final class GoogleCacheCleaningService: PathBasedCleaningService, @unchecked Sendable {
    init() {
        let base = "~/Library/Application Support/Google/Chrome/Default"
        super.init(category: .googleCache, targets: [
            CleanTarget("\(base)/Service Worker/CacheStorage", label: "Chrome service worker cache"),
            CleanTarget("\(base)/Service Worker/ScriptCache", label: "Chrome script cache"),
            CleanTarget("\(base)/Code Cache", label: "Chrome code cache"),
            CleanTarget("\(base)/GPUCache", label: "Chrome GPU cache"),
            CleanTarget("\(base)/DawnWebGPUCache", label: "Chrome WebGPU cache"),
            CleanTarget("\(base)/DawnGraphiteCache", label: "Chrome graphite cache"),
            // Componentes re-baixados pelo próprio Chrome quando necessários.
            CleanTarget(
                "~/Library/Application Support/Google/Chrome/OptGuideOnDeviceModel",
                label: "Chrome on-device AI model",
                strategy: .removeContents,
                aggressive: true
            ),
            CleanTarget(
                "~/Library/Application Support/Google/Chrome/component_crx_cache",
                label: "Chrome component cache",
                strategy: .removeContents
            ),
            CleanTarget(
                "~/Library/Application Support/Google/Chrome/screen_ai",
                label: "Chrome Screen AI",
                strategy: .removeContents,
                aggressive: true
            ),
            CleanTarget(
                "~/Library/Application Support/Google/Chrome/optimization_guide_model_store",
                label: "Chrome optimization models",
                strategy: .removeContents,
                aggressive: true
            )
        ])
    }
}
