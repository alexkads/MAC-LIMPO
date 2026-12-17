// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation
import UserNotifications

/// Notificação do fim de uma limpeza que terminou com o popover fechado, com
/// ações: **Mostrar resultado** e, se algo foi para o Lixo, **Esvaziar o Lixo…**
/// — que abre a Revisão (esvaziar apaga de vez; nunca direto da notificação).
enum CleaningNotifications {
    static let categoryIdentifier = "MACLIMPO.cleaningFinished"
    static let categoryWithTrashIdentifier = "MACLIMPO.cleaningFinished.trash"
    static let showResultAction = "MACLIMPO.showResult"
    static let emptyTrashAction = "MACLIMPO.emptyTrash"

    /// O que a pessoa escolheu na notificação, para o popover agir.
    enum Action: Equatable {
        case showResult
        case reviewEmptyTrash
    }

    /// Registra as categorias (com os botões) no centro de notificações.
    static func register() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let show = UNNotificationAction(identifier: showResultAction, title: String(localized: "Show Result"),
                                        options: [.foreground])
        let empty = UNNotificationAction(identifier: emptyTrashAction, title: String(localized: "Empty Trash…"),
                                         options: [.foreground])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: categoryIdentifier, actions: [show], intentIdentifiers: []),
            UNNotificationCategory(identifier: categoryWithTrashIdentifier, actions: [show, empty], intentIdentifiers: [])
        ])
    }

    /// Texto da notificação para uma limpeza terminada.
    static func content(for run: CleaningRun) -> (title: String, body: String, category: String) {
        let freed = Bytes.text(run.freed)
        let title = run.failures.isEmpty
            ? String(localized: "Cleanup finished: \(freed) freed")
            : String(localized: "Cleanup finished with errors: \(freed) freed")
        var body = inflected("^[\(run.results.count) categories](inflect: true) cleaned.")
        if run.movedToTrash > 0 {
            body += " " + String(localized: "\(Bytes.text(run.movedToTrash)) is in the Trash — empty it to get the space back.")
        }
        return (title, body, run.movedToTrash > 0 ? categoryWithTrashIdentifier : categoryIdentifier)
    }

    static func notifyFinished(_ run: CleaningRun) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let (title, body, category) = content(for: run)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.categoryIdentifier = category
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "cleaning-finished", content: content, trigger: nil))
        }
    }

    /// Traduz a resposta da notificação numa ação do popover (nil = só abrir).
    static func action(for actionIdentifier: String, category: String) -> Action? {
        switch actionIdentifier {
        case emptyTrashAction: .reviewEmptyTrash
        case showResultAction: .showResult
        case UNNotificationDefaultActionIdentifier where category.hasPrefix(categoryIdentifier): .showResult
        default: nil
        }
    }
}

extension Notification.Name {
    /// O AppDelegate recebeu uma ação de notificação (`object`: `CleaningNotifications.Action`).
    static let macLimpoNotificationAction = Notification.Name("MACLIMPO.notificationAction")
}
