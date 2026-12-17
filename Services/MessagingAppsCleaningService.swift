import Foundation

class MessagingAppsCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .messagingApps

    /// Caches e dados temporários de apps de mensagens
    private let messagingPaths: [(app: String, paths: [String])] = [
        ("WhatsApp", [
            "~/Library/Containers/com.whatsapp.WhatsApp/Data/Library/Caches",
            "~/Library/Containers/desktop.WhatsApp/Data/Library/Caches",
            "~/Library/Group Containers/group.net.whatsapp.WhatsApp.shared/Library/Caches",
            "~/Library/Group Containers/group.com.whatsapp.family/Library/Caches",
            // WhatsApp Desktop é Electron/Chromium: o cache real (grande) fica em
            // Application Support, não em Library/Caches. Service Worker costuma ser
            // o maior. Só caches regeneráveis — NÃO tocamos em IndexedDB, Local
            // Storage, databases, ChatStorage nem na mídia (dados do usuário).
            "~/Library/Containers/desktop.WhatsApp/Data/Library/Application Support/WhatsApp/Service Worker",
            "~/Library/Containers/desktop.WhatsApp/Data/Library/Application Support/WhatsApp/Cache",
            "~/Library/Containers/desktop.WhatsApp/Data/Library/Application Support/WhatsApp/Code Cache",
            "~/Library/Containers/desktop.WhatsApp/Data/Library/Application Support/WhatsApp/GPUCache",
            "~/Library/Containers/desktop.WhatsApp/Data/Library/Application Support/WhatsApp/DawnCache",
            "~/Library/Containers/desktop.WhatsApp/Data/Library/Application Support/WhatsApp/DawnGraphiteCache"
        ]),
        ("Microsoft Teams", [
            "~/Library/Containers/com.microsoft.teams2/Data/Library/Caches",
            "~/Library/Application Support/Microsoft/Teams/Cache",
            "~/Library/Application Support/Microsoft/Teams/GPUCache",
            "~/Library/Application Support/Microsoft/Teams/Code Cache",
            "~/Library/Application Support/Microsoft/Teams/Service Worker/CacheStorage",
            "~/Library/Group Containers/UBF8T346G9.com.microsoft.teams/Library/Caches",
            // Teams 2.x usa WebView2 (Chromium) — o cache real fica aqui (Service
            // Worker costuma ser o maior). São todos caches regeneráveis.
            "~/Library/Containers/com.microsoft.teams2/Data/Library/Application Support/Microsoft/MSTeams/EBWebView/component_crx_cache",
            "~/Library/Containers/com.microsoft.teams2/Data/Library/Application Support/Microsoft/MSTeams/EBWebView/GraphiteDawnCache",
            "~/Library/Containers/com.microsoft.teams2/Data/Library/Application Support/Microsoft/MSTeams/EBWebView/ShaderCache",
            "~/Library/Containers/com.microsoft.teams2/Data/Library/Application Support/Microsoft/MSTeams/EBWebView/GrShaderCache",
            "~/Library/Containers/com.microsoft.teams2/Data/Library/Application Support/Microsoft/MSTeams/EBWebView/WV2Profile_tfw/Service Worker",
            "~/Library/Containers/com.microsoft.teams2/Data/Library/Application Support/Microsoft/MSTeams/EBWebView/WV2Profile_tfw/GPUCache",
            "~/Library/Containers/com.microsoft.teams2/Data/Library/Application Support/Microsoft/MSTeams/EBWebView/WV2Profile_tfw/Code Cache",
            "~/Library/Containers/com.microsoft.teams2/Data/Library/Application Support/Microsoft/MSTeams/EBWebView/WV2Profile_tfw/DawnWebGPUCache",
            "~/Library/Containers/com.microsoft.teams2/Data/Library/Application Support/Microsoft/MSTeams/EBWebView/WV2Profile_tfw/DawnGraphiteCache"
        ]),
        ("Slack", [
            "~/Library/Application Support/Slack/Cache",
            "~/Library/Application Support/Slack/Code Cache",
            "~/Library/Application Support/Slack/GPUCache",
            "~/Library/Application Support/Slack/Service Worker",
            "~/Library/Caches/com.tinyspeck.slackmacgap"
        ]),
        ("Discord", [
            "~/Library/Application Support/discord/Cache",
            "~/Library/Application Support/discord/Code Cache",
            "~/Library/Application Support/discord/GPUCache",
            "~/Library/Caches/com.hnc.Discord"
        ]),
        ("Telegram", [
            "~/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/Library/Caches",
            "~/Library/Caches/ru.keepcoder.Telegram"
        ]),
        ("Zoom", [
            "~/Library/Application Support/zoom.us/data/ZoomAudioDevice",
            "~/Library/Application Support/zoom.us/AutoUpdater",
            "~/Library/Caches/us.zoom.xos",
            "~/Library/Logs/zoom.us"
        ])
    ]

    func scan(progress _: (@Sendable (String) -> Void)?) async -> ScanResult {
        var totalSize: Int64 = 0
        var pathSizes: [String: Int64] = [:]
        var items: [String] = []

        logger.log("Iniciando escaneamento de apps de mensagens", level: .info)

        for (app, paths) in messagingPaths {
            var appSize: Int64 = 0

            for path in paths {
                let expandedPath = fileHelper.expandPath(path)
                if fileHelper.fileExists(atPath: expandedPath) {
                    let size = await fileHelper.sizeOfDirectoryAsync(atPath: expandedPath)
                    appSize += size
                    pathSizes[expandedPath] = size
                }
            }

            if appSize > 0 {
                totalSize += appSize
                items.append("\(app): \(fileHelper.formatBytes(appSize))")
                logger.log("\(app): \(fileHelper.formatBytes(appSize))", level: .debug)
            }
        }

        // Verificar mídia antiga do WhatsApp (opcional - pode ser muito grande)
        let whatsappMediaSize = await scanWhatsAppMedia()
        if whatsappMediaSize > 0 {
            // Não adicionar ao total pois é conteúdo do usuário
            items.append("WhatsApp Mídia (arquivos antigos): \(fileHelper.formatBytes(whatsappMediaSize)) ⚠️")
            logger.log("WhatsApp Mídia antiga: \(fileHelper.formatBytes(whatsappMediaSize))", level: .info)
        }

        logger.log("Escaneamento de apps de mensagens concluído: \(fileHelper.formatBytes(totalSize))", level: .info)

        return ScanResult(
            category: category,
            estimatedSize: totalSize,
            itemCount: items.count,
            items: items,
            pathSizes: pathSizes
        )
    }

    func clean() async -> CleaningResult {
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        let errors: [String] = []

        logger.log("Iniciando limpeza de caches de apps de mensagens", level: .info)
        let startTime = Date()

        for (app, paths) in messagingPaths {
            for path in paths {
                let expandedPath = fileHelper.expandPath(path)
                if fileHelper.fileExists(atPath: expandedPath) {
                    // Limpar conteúdo do diretório, não o diretório em si
                    let contents = fileHelper.contentsOfDirectory(atPath: expandedPath)
                    var pathFreed: Int64 = 0

                    for item in contents {
                        let itemPath = (expandedPath as NSString).appendingPathComponent(item)
                        let itemSize = await fileHelper.sizeOfDirectoryAsync(atPath: itemPath)
                        do {
                            try fileHelper.removeItem(atPath: itemPath)
                            pathFreed += itemSize
                            filesRemoved += 1
                        } catch {
                            // Ignorar erros individuais
                        }
                    }

                    if pathFreed > 0 {
                        bytesRemoved += pathFreed
                        logger.log("Limpou \(app): \(fileHelper.formatBytes(pathFreed))", level: .debug)
                    }
                }
            }
        }

        let executionTime = Date().timeIntervalSince(startTime)
        logger.log(
            "Limpeza de apps de mensagens concluída: \(fileHelper.formatBytes(bytesRemoved)) liberados",
            level: .info
        )

        return CleaningResult(
            category: category,
            bytesRemoved: bytesRemoved,
            filesRemoved: filesRemoved,
            errors: errors,
            executionTime: executionTime,
            success: errors.isEmpty
        )
    }

    /// Escanear mídia antiga do WhatsApp (downloads antigos)
    private func scanWhatsAppMedia() async -> Int64 {
        let mediaPaths = [
            "~/Library/Containers/desktop.WhatsApp/Data/Library/Application Support/WhatsApp/Media",
            "~/Library/Group Containers/group.net.whatsapp.WhatsApp.shared/Message/Media"
        ]

        var oldMediaSize: Int64 = 0
        let cutoffDate = Calendar.current.date(byAdding: .day, value: -90, to: Date())!

        // Enumerador baseado em URL com atributos pré-buscados: evita um stat
        // extra por arquivo (a versão antiga chamava attributesOfItem para cada
        // um dos milhares de arquivos de mídia).
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        for mediaPath in mediaPaths {
            let expandedPath = fileHelper.expandPath(mediaPath)
            guard fileHelper.fileExists(atPath: expandedPath) else { continue }

            let enumerator = FileManager.default.enumerator(
                at: URL(fileURLWithPath: expandedPath),
                includingPropertiesForKeys: Array(keys)
            )
            while let fileURL = enumerator?.nextObject() as? URL {
                guard let values = try? fileURL.resourceValues(forKeys: keys),
                      values.isRegularFile == true,
                      let modDate = values.contentModificationDate,
                      modDate < cutoffDate
                else { continue }
                oldMediaSize += Int64(values.fileSize ?? 0)
            }
        }

        return oldMediaSize
    }
}
