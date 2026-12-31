import Foundation

class XcodeCacheCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .xcodeCache

    /// Caches e dados derivados do Xcode. Ficam de fora de propósito:
    /// `Archives` — os dSYMs das versões publicadas, sem eles não dá para ler
    /// crash reports; quem apaga é o Organizer do Xcode — e
    /// `~/Library/org.swift.swiftpm`, que é configuração e confiança de pacotes
    /// do SwiftPM, não cache. Os simuladores são da categoria iOS Simulators.
    static let xcodePaths = [
        // DerivedData - arquivos de build temporários
        "~/Library/Developer/Xcode/DerivedData",

        // Device Support - símbolos de debug de dispositivos físicos
        "~/Library/Developer/Xcode/iOS DeviceSupport",
        "~/Library/Developer/Xcode/watchOS DeviceSupport",
        "~/Library/Developer/Xcode/tvOS DeviceSupport",
        "~/Library/Developer/Xcode/visionOS DeviceSupport",

        // Caches do Xcode
        "~/Library/Caches/com.apple.dt.Xcode",

        // Caches do Simulator
        "~/Library/Developer/CoreSimulator/Caches",

        // Logs do Xcode
        "~/Library/Developer/Xcode/UserData/IDEEditorInteractivityHistory",
        "~/Library/Developer/Xcode/UserData/IB Support",

        // Swift Package Manager caches
        "~/Library/Caches/org.swift.swiftpm",

        // Index e precompiled modules
        "~/Library/Developer/Xcode/UserData/PreviewDevices",

        // DocumentRevisions
        "~/Library/Developer/Xcode/UserData/DocumentRevisions-V100",

        // Xcode previews temporários
        "~/Library/Developer/Xcode/UserData/Previews",

        // Produtos de build antigos
        "~/Library/Developer/Xcode/Products",

        // Cache de documentação (DocC/Apple docs); re-baixado sob demanda
        "~/Library/Developer/Xcode/DocumentationCache"
    ]

    private let activity: @Sendable () -> Activity

    init(activity: @escaping @Sendable () -> Activity = Activity.current) {
        self.activity = activity
    }

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        var totalSize: Int64 = 0
        var pathSizes: [String: Int64] = [:]
        var items: [String] = []
        var kept: [String] = []
        var keptSize: Int64 = 0
        let activity = activity()

        logger.log("Iniciando escaneamento do ambiente de desenvolvimento Xcode", level: .info)
        progress?(String(localized: "Checking Xcode paths…"))

        for path in Self.xcodePaths {
            let expandedPath = fileHelper.expandPath(path)
            if fileHelper.fileExists(atPath: expandedPath) {
                let readablePath = getReadableName(for: path)
                if let user = Self.user(of: expandedPath, activity: activity) {
                    let size = await fileHelper.sizeOfDirectoryAsync(atPath: expandedPath)
                    if size > 0 {
                        keptSize += size
                        kept.append(String(localized: "\(readablePath) (\(fileHelper.formatBytes(size))) — in use by \(user)"))
                    }
                    continue
                }
                progress?(String(localized: "Scanning \(readablePath)…"))

                let size = await fileHelper.sizeOfDirectoryAsync(atPath: expandedPath)
                if size > 0 {
                    totalSize += size
                    pathSizes[expandedPath] = size
                    items.append("\(readablePath): \(fileHelper.formatBytes(size))")
                    logger.log("Encontrado: \(readablePath) - \(fileHelper.formatBytes(size))", level: .debug)
                }
            }
        }

        logger.log(
            "Escaneamento concluído: \(fileHelper.formatBytes(totalSize)) em \(items.count) categorias",
            level: .info
        )

        var result = ScanResult(
            category: category,
            estimatedSize: totalSize,
            itemCount: items.count,
            items: items,
            pathSizes: pathSizes
        )
        result.keptSize = keptSize
        result.keptItems = kept
        return result
    }

    /// Quem usa a pasta agora. Com um `xcodebuild` rodando, o DerivedData inteiro
    /// fica: apagá-lo no meio derruba o build ou os testes.
    static func user(of path: String, activity: Activity) -> String? {
        if path.hasSuffix("/DerivedData"), activity.processes?.contains(where: { $0.name == "xcodebuild" }) != false {
            return "xcodebuild"
        }
        return activity.user(of: path)
    }

    /// Mapear caminhos para nomes mais legíveis
    private func getReadableName(for path: String) -> String {
        switch path {
        case let p where p.contains("DerivedData"):
            "DerivedData (builds temporários)"
        case let p where p.contains("iOS DeviceSupport"):
            "iOS DeviceSupport (símbolos)"
        case let p where p.contains("watchOS DeviceSupport"):
            "watchOS DeviceSupport (símbolos)"
        case let p where p.contains("tvOS DeviceSupport"):
            "tvOS DeviceSupport (símbolos)"
        case let p where p.contains("visionOS DeviceSupport"):
            "visionOS DeviceSupport (símbolos)"
        case let p where p.contains("com.apple.dt.Xcode"):
            "Caches do Xcode"
        case let p where p.contains("CoreSimulator/Caches"):
            "Caches do Simulator"
        case let p where p.contains("swiftpm"):
            "Swift Package Manager"
        case let p where p.contains("Previews"):
            "Xcode Previews"
        case let p where p.contains("Products"):
            "Build Products"
        case let p where p.contains("DocumentationCache"):
            "Documentation cache"
        default:
            (path as NSString).lastPathComponent
        }
    }

    func clean() async -> CleaningResult {
        let startTime = Date()
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []

        logger.log("Iniciando limpeza do ambiente de desenvolvimento Xcode", level: .info)

        // 1. Limpar caches e derived data
        for path in Self.xcodePaths {
            let expandedPath = fileHelper.expandPath(path)
            if fileHelper.fileExists(atPath: expandedPath), Self.user(of: expandedPath, activity: activity()) == nil {
                let size = await fileHelper.sizeOfDirectoryAsync(atPath: expandedPath)
                let readableName = getReadableName(for: path)

                logger.log("Limpando \(readableName)...", level: .info)

                let contents = fileHelper.contentsOfDirectory(atPath: expandedPath)

                for item in contents {
                    let itemPath = (expandedPath as NSString).appendingPathComponent(item)
                    do {
                        try fileHelper.removeItem(atPath: itemPath)
                        filesRemoved += 1
                        logger.log("Removido: \(item)", level: .debug)
                    } catch {
                        let errorMsg = String(localized: "Failed to remove \(item): \(error.localizedDescription)")
                        errors.append(errorMsg)
                        logger.log(errorMsg, level: .error)
                    }
                }

                bytesRemoved += size
            }
        }

        // Os `.build` dos pacotes SwiftPM são do Project Builds: lá só saem os
        // produtos (debug/release), nunca checkouts editados, e vão para o Lixo.

        let executionTime = Date().timeIntervalSince(startTime)

        logger.log(
            "Limpeza concluída: \(fileHelper.formatBytes(bytesRemoved)) removidos, \(filesRemoved) arquivos",
            level: .info
        )

        return CleaningResult(
            category: category,
            bytesRemoved: bytesRemoved,
            filesRemoved: filesRemoved,
            errors: errors,
            executionTime: executionTime,
            success: errors.count < filesRemoved / 2
        )
    }
}
