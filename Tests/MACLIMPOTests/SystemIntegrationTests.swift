import UserNotifications
import XCTest
@testable import MAC_LIMPO

/// App Intents (entidade por categoria, confirmações) e as ações da
/// notificação do fim da limpeza.
final class SystemIntegrationTests: XCTestCase {
    func testEveryRegisteredCategoryIsAnEntity() async throws {
        let suggested = try await CleaningCategoryQuery().suggestedEntities()
        XCTAssertEqual(Set(suggested.compactMap(\.category)), Set(CleaningServiceRegistry.shared.services.keys))
    }

    func testEntitiesResolveByIdentifierAndIgnoreUnknownOnes() async throws {
        let found = try await CleaningCategoryQuery().entities(for: [CleaningCategory.xcodeCache.rawValue, "nada disso"])
        XCTAssertEqual(found.map(\.category), [.xcodeCache])
    }

    func testEntitiesMatchByName() async throws {
        let found = try await CleaningCategoryQuery().entities(matching: "xcode")
        XCTAssertTrue(found.contains { $0.category == .xcodeCache })
        XCTAssertFalse(found.contains { $0.category == .trash })
    }

    func testSpotlightAttributesCarryNameAndDescription() {
        let set = CleaningCategoryEntity(.xcodeCache).attributeSet
        XCTAssertEqual(set.displayName, CleaningCategory.xcodeCache.displayName)
        XCTAssertEqual(set.contentDescription, CleaningCategory.xcodeCache.description)
        XCTAssertTrue(set.keywords?.contains(CleaningCategory.xcodeCache.rawValue) ?? false)
    }

    /// A confirmação diz a verdade sobre o destino: o Lixo apaga de vez; as
    /// categorias que mandam para o Lixo dizem que dá para restaurar.
    func testConfirmationTellsWhetherItIsPermanent() {
        let trash = CleanCategoryIntent.confirmation(for: .trash, size: "1 GB")
        XCTAssertEqual(CleaningCategory.trash.removal, .permanent)
        XCTAssertTrue(trash.contains("deleted for good"))
        let downloads = CleanCategoryIntent.confirmation(for: .downloads, size: "1 GB")
        XCTAssertEqual(CleaningCategory.downloads.removal, .trash)
        XCTAssertTrue(downloads.contains("Trash"))
        XCTAssertFalse(downloads.contains("deleted for good"))
    }

    // MARK: - Notificação do fim da limpeza

    private func run(movedToTrash: Bool, failing: Bool = false) -> CleaningRun {
        let category: CleaningCategory = movedToTrash ? .downloads : .xcodeCache
        var run = CleaningRun(categories: [category], estimates: [category: 1000], started: Date())
        run.results[category] = CleaningResult(category: category, bytesRemoved: 2_000_000, filesRemoved: 3,
                                               errors: failing ? ["x"] : [], executionTime: 1)
        run.finished = Date()
        return run
    }

    func testNotificationOffersEmptyTrashOnlyWhenSomethingWentToTheTrash() {
        XCTAssertEqual(CleaningNotifications.content(for: run(movedToTrash: true)).category,
                       CleaningNotifications.categoryWithTrashIdentifier)
        XCTAssertEqual(CleaningNotifications.content(for: run(movedToTrash: false)).category,
                       CleaningNotifications.categoryIdentifier)
    }

    func testNotificationTitleMentionsErrors() {
        let ok = CleaningNotifications.content(for: run(movedToTrash: false)).title
        let failed = CleaningNotifications.content(for: run(movedToTrash: false, failing: true)).title
        XCTAssertNotEqual(ok, failed)
        XCTAssertTrue(failed.contains("errors"))
    }

    /// "Esvaziar o Lixo…" só abre a Revisão; tocar na notificação mostra o resultado.
    func testNotificationActionsMapToPopoverScreens() {
        XCTAssertEqual(CleaningNotifications.action(for: CleaningNotifications.emptyTrashAction,
                                                    category: CleaningNotifications.categoryWithTrashIdentifier),
                       .reviewEmptyTrash)
        XCTAssertEqual(CleaningNotifications.action(for: UNNotificationDefaultActionIdentifier,
                                                    category: CleaningNotifications.categoryIdentifier),
                       .showResult)
        // A notificação de versão nova só abre o popover.
        XCTAssertNil(CleaningNotifications.action(for: UNNotificationDefaultActionIdentifier, category: ""))
    }
}
