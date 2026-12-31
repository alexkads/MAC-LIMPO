import AppIntents
import AppKit
import CoreSpotlight
import Foundation

// App Intents do MAC-LIMPO: Atalhos, Spotlight, Siri e Apple Intelligence.
//
// Tudo passa pelo `CleaningServiceRegistry` (a mesma lista do popover). Só
// aparecem no sistema se o bundle levar `Contents/Resources/Metadata.appintents`
// — o `Scripts/bundle-app.sh` gera esse metadado (o `swift build` sozinho não).

// MARK: - Entidade: uma categoria de limpeza

/// Uma categoria de limpeza ("Xcode Cache", "Lixo"…) como entidade do sistema:
/// parâmetro dos intents e item no Spotlight.
struct CleaningCategoryEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Cleaning Category", numericFormat: "\(placeholder: .int) cleaning categories"
    )
    static let defaultQuery = CleaningCategoryQuery()

    /// O rawValue da categoria (identidade estável, nunca traduzida).
    let id: String

    var category: CleaningCategory? { CleaningCategory(rawValue: id) }

    init(_ category: CleaningCategory) {
        id = category.rawValue
    }

    var displayRepresentation: DisplayRepresentation {
        guard let category else { return DisplayRepresentation(title: "\(id)") }
        return DisplayRepresentation(
            title: "\(category.displayName)",
            subtitle: "\(category.description)",
            image: .init(systemName: category.icon)
        )
    }

    /// O Spotlight acha a categoria pelo nome traduzido, pela descrição e pelo
    /// nome em inglês.
    var attributeSet: CSSearchableItemAttributeSet {
        let set = CSSearchableItemAttributeSet()
        guard let category else { return set }
        set.displayName = category.displayName
        set.title = category.displayName
        set.contentDescription = category.description
        set.keywords = [category.rawValue, category.group.title, "MAC-LIMPO", String(localized: "clean"), String(localized: "cache")]
        return set
    }

    static var all: [CleaningCategoryEntity] {
        CleaningServiceRegistry.shared.services.keys.sortedForDisplay().map(CleaningCategoryEntity.init)
    }
}

struct CleaningCategoryQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [CleaningCategoryEntity] {
        identifiers.compactMap(CleaningCategory.init(rawValue:))
            .filter { CleaningServiceRegistry.shared.services[$0] != nil }
            .map(CleaningCategoryEntity.init)
    }

    func entities(matching string: String) async throws -> [CleaningCategoryEntity] {
        CleaningCategoryEntity.all.filter { $0.category?.matchesSearch(string) ?? false }
    }

    func suggestedEntities() async throws -> [CleaningCategoryEntity] {
        CleaningCategoryEntity.all
    }
}

// MARK: - Avisos para o popover

extension Notification.Name {
    /// Um intent limpou categorias (`userInfo["categories"]`: `[CleaningCategory]`):
    /// o popover mede de novo.
    static let macLimpoCategoriesCleaned = Notification.Name("MACLIMPO.categoriesCleaned")
}

enum IntentSupport {
    static func scanAll() async -> [ScanResult] {
        let services = CleaningServiceRegistry.shared.services
        return await withTaskGroup(of: ScanResult.self, returning: [ScanResult].self) { group in
            for service in services.values {
                group.addTask { await service.scanOffPool(progress: nil) }
            }
            var results: [ScanResult] = []
            for await result in group {
                results.append(result)
            }
            return results
        }
    }

    @MainActor
    static func announceCleaned(_ categories: [CleaningCategory]) {
        NotificationCenter.default.post(name: .macLimpoCategoriesCleaned, object: nil,
                                        userInfo: ["categories": categories])
    }

    /// Indexa as categorias no Spotlight (chamado na abertura; barato).
    static func indexInSpotlight() {
        Task.detached(priority: .utility) {
            try? await CSSearchableIndex.default().indexAppEntities(CleaningCategoryEntity.all)
        }
    }
}

// MARK: - Consultas (não apagam nada)

/// Read-only storage scan exposed to Siri, Shortcuts and Apple Intelligence.
struct ScanStorageIntent: AppIntent {
    static let title: LocalizedStringResource = "Scan Mac Storage"
    static let description = IntentDescription(
        "Scans MAC-LIMPO cleaning categories and reports reclaimable space."
    )

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let results = await IntentSupport.scanAll()
            .filter { !$0.category.requiresItemChoice }
        let total = ScanResult.totalEstimatedSize(results)
        let size = FileSystemHelper.shared.formatBytes(total)
        let categories = results.filter { $0.estimatedSize > 0 }.count
        let message = String(
            localized: "MAC-LIMPO found \(size) of potentially reclaimable space across \(categories) categories."
        )
        return .result(value: message, dialog: IntentDialog(stringLiteral: message))
    }
}

/// Quanto uma categoria pode liberar, em bytes.
struct CategorySizeIntent: AppIntent {
    static let title: LocalizedStringResource = "Measure Cleaning Category"
    static let description = IntentDescription("Measures how much space one MAC-LIMPO category can free, without deleting anything.")

    @Parameter(title: "Category")
    var category: CleaningCategoryEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Measure \(\.$category)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        guard let kind = category.category, let service = CleaningServiceRegistry.shared.services[kind] else {
            throw IntentError.unknownCategory
        }
        let result = await service.scanOffPool(progress: nil)
        let size = FileSystemHelper.shared.formatBytes(result.estimatedSize)
        let message = String(localized: "\(kind.displayName) can free \(size).")
        return .result(value: Int(result.estimatedSize), dialog: IntentDialog(stringLiteral: message))
    }
}

/// Espaço livre e total do disco de inicialização.
struct FreeSpaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Free Disk Space"
    static let description = IntentDescription("Reports the free and total space of the startup disk, in bytes.")

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let helper = FileSystemHelper.shared
        let free = helper.availableDiskSpace()
        let total = helper.totalDiskSpace()
        let percent = total > 0 ? Int((Double(free) / Double(total) * 100).rounded()) : 0
        let message = String(
            localized: "\(helper.formatBytes(free)) free of \(helper.formatBytes(total)) (\(percent)%)."
        )
        return .result(value: Int(free), dialog: IntentDialog(stringLiteral: message))
    }
}

/// Uma recomendação local, gerada pelo modelo da Apple Intelligence no Mac.
struct StorageInsightIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Storage Advice"
    static let description = IntentDescription(
        "Asks Apple Intelligence, on this Mac, for a short recommendation based on what MAC-LIMPO measured. Only category names and sizes are used."
    )

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let results = await IntentSupport.scanAll()
        let helper = FileSystemHelper.shared
        let total = helper.totalDiskSpace()
        let text = try await AppleIntelligenceService.shared.generateStorageInsight(
            scanResults: results, totalDiskSpace: total, usedDiskSpace: total - helper.availableDiskSpace()
        )
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }
}

// MARK: - Limpeza (com confirmação)

/// Limpa uma categoria. Sempre pede confirmação, dizendo se vai para o Lixo
/// ou se sai de vez.
struct CleanCategoryIntent: AppIntent {
    static let title: LocalizedStringResource = "Clean Category"
    static let description = IntentDescription("Cleans one MAC-LIMPO category after confirmation.")

    @Parameter(title: "Category")
    var category: CleaningCategoryEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Clean \(\.$category)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        guard let kind = category.category, let service = CleaningServiceRegistry.shared.services[kind] else {
            throw IntentError.unknownCategory
        }
        guard !kind.requiresItemChoice else { throw IntentError.needsItemChoice }
        let estimate = await service.scanOffPool(progress: nil).estimatedSize
        let size = FileSystemHelper.shared.formatBytes(estimate)
        try await requestConfirmation(
            actionName: .continue,
            dialog: IntentDialog(stringLiteral: CleanCategoryIntent.confirmation(for: kind, size: size))
        )
        let result = await service.cleanOffPool()
        await IntentSupport.announceCleaned([kind])
        let freed = FileSystemHelper.shared.formatBytes(result.bytesRemoved)
        let message = result.errors.isEmpty
            ? String(localized: "\(kind.displayName): \(freed) cleaned.")
            : String(localized: "\(kind.displayName): \(freed) cleaned, with \(result.errors.count) errors.")
        return .result(value: Int(result.bytesRemoved), dialog: IntentDialog(stringLiteral: message))
    }

    /// O texto da confirmação, conforme a categoria apaga de vez ou manda para o Lixo.
    static func confirmation(for category: CleaningCategory, size: String) -> String {
        if category == .docker, CleaningOptions.shared.dockerFullCleanup {
            return String(localized: "Clean \(category.displayName) (\(size))? Docker full cleanup is on: all containers are stopped and deleted for good, with all images and volumes — databases included.")
        }
        switch category.removal {
        case .permanent:
            return String(localized: "Clean \(category.displayName) (\(size))? This is deleted for good and can't be restored.")
        case .trash:
            return String(localized: "Clean \(category.displayName) (\(size))? Items go to the Trash and can be restored until you empty it.")
        }
    }
}

/// Destructive action exposed through the standard App Intents confirmation flow.
struct CleanAllStorageIntent: AppIntent {
    static let title: LocalizedStringResource = "Clean Mac Storage"
    static let description = IntentDescription(
        "Cleans eligible MAC-LIMPO targets after confirmation."
    )

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        try await requestConfirmation(
            actionName: .continue,
            dialog: IntentDialog("This will clean eligible targets. Rust projects use cargo clean, which permanently deletes build artifacts. Continue?")
        )

        // Como no Clean All do popover, a Lixeira fica de fora: esvaziá-la aqui
        // apagaria de vez o que as outras categorias acabaram de mandar para lá.
        // Com a limpeza total do Docker ligada, ele também fica: apagar todos os
        // contêineres e volumes pede uma confirmação que diga isso.
        let skipsDocker = CleaningOptions.shared.dockerFullCleanup
        let services = CleaningServiceRegistry.shared.services.filter {
            $0.key.includedInCleanAll && !($0.key == .docker && skipsDocker)
        }
        let results = await withTaskGroup(of: CleaningResult.self, returning: [CleaningResult].self) { group in
            for service in services.values {
                group.addTask { await service.cleanOffPool() }
            }

            var results: [CleaningResult] = []
            for await result in group {
                results.append(result)
            }
            return results
        }
        await IntentSupport.announceCleaned(Array(services.keys))

        let bytes = results.reduce(Int64.zero) { $0 + $1.bytesRemoved }
        let files = results.reduce(0) { $0 + $1.filesRemoved }
        let size = FileSystemHelper.shared.formatBytes(bytes)
        let message = String(localized: "MAC-LIMPO moved \(size) to the Trash from \(files) items.")
        return .result(value: message, dialog: IntentDialog(stringLiteral: message))
    }
}

// MARK: - Abrir o app

/// Abre o popover na barra de menus.
struct OpenMACLIMPOIntent: AppIntent {
    static let title: LocalizedStringResource = "Open MAC-LIMPO"
    static let description = IntentDescription("Opens the MAC-LIMPO popover in the menu bar.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDelegate.shared?.showPopover()
        return .result()
    }
}

/// Abre o Disk X-Ray.
struct OpenDiskXRayIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Disk X-Ray"
    static let description = IntentDescription("Opens the MAC-LIMPO Disk X-Ray window, which maps every byte of the disk.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDelegate.shared?.openDiskXRayWindow()
        return .result()
    }
}

enum IntentError: Error, CustomLocalizedStringResourceConvertible {
    case unknownCategory
    /// Emuladores do Android: a escolha é um a um, no app.
    case needsItemChoice

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .unknownCategory: "This cleaning category isn't available."
        case .needsItemChoice: "Open MAC-LIMPO to choose which items to remove: this category holds data that can't be recreated."
        }
    }
}

// MARK: - Atalhos prontos (Spotlight, Siri, app Atalhos)

struct MACLIMPOShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ScanStorageIntent(),
            phrases: [
                "Scan storage with \(.applicationName)",
                "How much space can \(.applicationName) reclaim"
            ],
            shortTitle: "Scan storage",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: FreeSpaceIntent(),
            phrases: [
                "How much free space with \(.applicationName)",
                "Free disk space in \(.applicationName)"
            ],
            shortTitle: "Free space",
            systemImageName: "internaldrive"
        )
        AppShortcut(
            intent: CleanCategoryIntent(),
            phrases: [
                "Clean \(\.$category) with \(.applicationName)",
                "Clean a category with \(.applicationName)"
            ],
            shortTitle: "Clean category",
            systemImageName: "trash"
        )
        AppShortcut(
            intent: CategorySizeIntent(),
            phrases: [
                "How much can \(\.$category) free in \(.applicationName)",
                "Measure a category with \(.applicationName)"
            ],
            shortTitle: "Measure category",
            systemImageName: "chart.bar.xaxis"
        )
        AppShortcut(
            intent: OpenDiskXRayIntent(),
            phrases: ["Open Disk X-Ray in \(.applicationName)"],
            shortTitle: "Disk X-Ray",
            systemImageName: "square.grid.3x3.fill"
        )
        AppShortcut(
            intent: StorageInsightIntent(),
            phrases: ["Get storage advice from \(.applicationName)"],
            shortTitle: "Storage advice",
            systemImageName: "lightbulb"
        )
        AppShortcut(
            intent: CleanAllStorageIntent(),
            phrases: ["Clean storage with \(.applicationName)"],
            shortTitle: "Clean storage",
            systemImageName: "sparkles"
        )
    }
}
