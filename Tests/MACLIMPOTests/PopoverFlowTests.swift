// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

@testable import MAC_LIMPO
import XCTest

/// A revisão separa "sai de vez" de "vai para o Lixo": a classificação tem de
/// seguir o que cada service faz de verdade.
final class CleaningCategoryRemovalTests: XCTestCase {
    func testPathBasedServicesGoToTheTrash() {
        for (category, service) in CleaningServiceRegistry.shared.services where service is PathBasedCleaningService {
            XCTAssertEqual(category.removal, .trash, "\(category.rawValue) herda de PathBasedCleaningService e manda para o Lixo")
        }
    }

    func testToolBasedAndEmptyingCategoriesArePermanent() {
        for category: CleaningCategory in [.trash, .rustTargets, .cargoBuildCache, .docker, .homebrew, .xcodeCache, .iosSimulators, .logs] {
            XCTAssertEqual(category.removal, .permanent, category.rawValue)
        }
    }

    func testEveryRegisteredCategoryIsClassified() {
        XCTAssertEqual(Set(CleaningServiceRegistry.shared.services.keys), Set(CleaningCategory.allCases))
        let trash = CleaningCategory.allCases.filter { $0.removal == .trash }
        XCTAssertFalse(trash.isEmpty)
        XCTAssertFalse(trash.contains(.trash), "esvaziar o Lixo não vai para o Lixo")
    }
}

final class CleaningRunTests: XCTestCase {
    func testTotalsSeparateTheTrashFromWhatLeftForGood() {
        var run = CleaningRun(
            categories: [.rustTargets, .cargo, .browserCache],
            estimates: [.rustTargets: 1_000, .cargo: 300, .browserCache: 200],
            started: Date(timeIntervalSince1970: 0)
        )
        XCTAssertEqual(run.estimatedTotal, 1_500)
        XCTAssertFalse(run.isFinished)

        run.results[.rustTargets] = CleaningResult(category: .rustTargets, bytesRemoved: 1_000, filesRemoved: 10)
        run.results[.cargo] = CleaningResult(category: .cargo, bytesRemoved: 300, filesRemoved: 4)
        run.results[.browserCache] = CleaningResult(category: .browserCache, bytesRemoved: 150, filesRemoved: 2, errors: ["Chrome em uso"])
        run.finished = Date(timeIntervalSince1970: 18)

        XCTAssertEqual(run.freed, 1_450)
        XCTAssertEqual(run.movedToTrash, 450, "só Cargo e navegadores vão para o Lixo")
        XCTAssertEqual(run.filesRemoved, 16)
        XCTAssertEqual(run.duration, 18)
        XCTAssertEqual(run.failures.map(\.category), [.browserCache])
    }
}
