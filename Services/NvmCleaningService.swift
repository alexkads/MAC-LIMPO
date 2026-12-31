import Foundation

/// Node Versions: versões antigas do Node.js de qualquer gerenciador — nvm
/// (respeitando `NVM_DIR`), fnm, volta, asdf, mise e n. Em cada um ficam a
/// versão padrão e a mais nova de cada major (18.x, 20.x, 22.x…); o resto vai
/// para o Lixo e volta com o `install` do próprio gerenciador.
///
/// Os alvos são recalculados a cada scan e limpeza: instalar ou trocar a versão
/// padrão com o app aberto não deixa a lista velha.
final class NvmCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .nvmVersions
    private let managers: @Sendable () -> NodeVersionManagers
    private let useTrash: Bool

    init(managers: @escaping @Sendable () -> NodeVersionManagers = { NodeVersionManagers() }, useTrash: Bool = true) {
        self.managers = managers
        self.useTrash = useTrash
    }

    /// Versões que podem sair agora, em todos os gerenciadores.
    static func obsoleteVersionTargets(_ managers: NodeVersionManagers) -> [CleanTarget] {
        managers.installations().flatMap { installation in
            NodeVersionManagers.obsoleteVersions(installation).filter {
                NodeVersionManagers.globalPackages($0).isEmpty
            }.map { version in
                CleanTarget(version.path,
                            label: String(localized: "Node \(version.name) (old, \(version.manager.rawValue))"))
            }
        }
    }

    private func pathService() -> PathBasedCleaningService {
        PathBasedCleaningService(category: category, targets: Self.obsoleteVersionTargets(managers()), useTrash: useTrash)
    }

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        var result = await pathService().scan(progress: progress)
        // Pacotes globais não voltam com o `install` do gerenciador: a versão fica.
        let kept = managers().installations().flatMap(NodeVersionManagers.obsoleteVersions)
            .map { (version: $0, packages: NodeVersionManagers.globalPackages($0)) }
            .filter { !$0.packages.isEmpty }
        let sizes = await fileHelper.sizesOfDirectoriesAsync(atPaths: kept.map(\.version.path))
        for (version, packages) in kept {
            let size = sizes[version.path] ?? 0
            let names = packages.prefix(4).joined(separator: ", ")
            result.keptSize += size
            result.keptItems.append(String(
                localized: "Node \(version.name) (\(fileHelper.formatBytes(size))) — has global packages: \(names)"
            ))
        }
        return result
    }

    func clean() async -> CleaningResult {
        await pathService().clean()
    }
}
