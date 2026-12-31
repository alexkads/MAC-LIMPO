import Combine
import Foundation

protocol CleaningService: Sendable {
    var category: CleaningCategory { get }

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult
    func clean() async -> CleaningResult
}

/// Categoria em que a pessoa escolhe item por item (`requiresItemChoice`).
/// `clean()` sem escolha não remove nada.
protocol ItemChoosingService: CleaningService {
    /// Limpa só as escolhas (`CleaningChoice.id`) que ainda podem sair.
    func clean(only ids: Set<String>) async -> CleaningResult
}

class BaseCleaningService: @unchecked Sendable {
    let fileHelper = FileSystemHelper.shared
    let shell = ShellExecutor.shared
}
