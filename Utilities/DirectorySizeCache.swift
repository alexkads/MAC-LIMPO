import Foundation
import Synchronization

/// Tamanhos de diretório já medidos, válidos enquanto a pasta não mudar.
///
/// Medir de novo cada `node_modules` a cada scan (hoje são centenas em
/// `~/Projects`) relia os metadados de milhões de arquivos toda vez. Aqui a
/// medição é reaproveitada enquanto a data de modificação do diretório for a
/// mesma — `npm`, `pnpm` e `yarn` regravam um arquivo de controle na raiz do
/// `node_modules` a cada instalação (`.package-lock.json`, `.modules.yaml`,
/// `.yarn-integrity`), o que muda essa data. Mudanças que não tocam a raiz não
/// são vistas, então toda entrada expira depois de `lifetime` de qualquer forma.
final class DirectorySizeCache: Sendable {
    private struct Entry: Sendable {
        let size: Int64
        let modifiedAt: Date
        let measuredAt: Date
    }

    private let entries = Mutex<[String: Entry]>([:])
    private let lifetime: TimeInterval
    private let now: @Sendable () -> Date

    init(lifetime: TimeInterval = 6 * 3600, now: @escaping @Sendable () -> Date = Date.init) {
        self.lifetime = lifetime
        self.now = now
    }

    /// Tamanho guardado para `path`, se a pasta não mudou e a medição não expirou.
    func size(for path: String, modifiedAt: Date) -> Int64? {
        guard let entry = entries.withLock({ $0[path] }),
              entry.modifiedAt == modifiedAt,
              now().timeIntervalSince(entry.measuredAt) < lifetime
        else { return nil }
        return entry.size
    }

    func store(_ size: Int64, for path: String, modifiedAt: Date) {
        let entry = Entry(size: size, modifiedAt: modifiedAt, measuredAt: now())
        entries.withLock { $0[path] = entry }
    }

    func removeAll() {
        entries.withLock { $0.removeAll() }
    }
}
