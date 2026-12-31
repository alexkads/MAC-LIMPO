import Foundation

/// Só o cache do Messages sai. Os anexos ficam: são o histórico das conversas, e
/// quem decide apagá-los é a pessoa, no Messages ou em Ajustes › Armazenamento.
/// Antes o scan somava os anexos ao total, e a limpeza nunca os tocava.
final class MessagesAttachmentsCleaningService: PathBasedCleaningService, @unchecked Sendable {
    static let attachmentsPath = "~/Library/Messages/Attachments"

    init() {
        super.init(category: .messagesAttachments, targets: [
            CleanTarget("~/Library/Messages/Cache", label: "Messages cache", strategy: .removeContents)
        ])
    }

    /// Os anexos aparecem como guardados, fora do total.
    override func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        var result = await super.scan(progress: progress)
        let attachments = fileHelper.expandPath(Self.attachmentsPath)
        guard PermissionsHelper.hasFullDiskAccessCached(), fileHelper.fileExists(atPath: attachments) else { return result }
        let size = await fileHelper.sizeOfDirectoryAsync(atPath: attachments)
        if size > 0 {
            result.keptSize += size
            result.keptItems.append(String(
                localized: "Attachments (\(fileHelper.formatBytes(size))) — your message history; remove them in Messages or in System Settings › Storage"
            ))
        }
        return result
    }
}
