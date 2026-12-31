import Foundation

/// Cópias de anexos abertos no Mail, paradas há 30 dias. Vão para a Lixeira: a
/// pessoa pode ter editado e salvo o arquivo ali. O banco do Mail nunca é tocado.
final class MailAttachmentsCleaningService: PathBasedCleaningService, @unchecked Sendable {
    init() {
        super.init(category: .mailAttachments, targets: [
            // O Mail atual usa a pasta do contêiner; a outra é das versões antigas.
            "~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads", "~/Library/Mail Downloads"
        ].map { CleanTarget($0, strategy: .removeContents, olderThanDays: 30) })
    }
}
