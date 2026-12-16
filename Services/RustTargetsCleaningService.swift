import Foundation

/// Limpa os diretórios `target/` gerados pelo Cargo nos projetos Rust.
///
/// Separado de `ProjectCleaningService` porque um único `target/` costuma ser a
/// maior pasta do disco inteiro (dezenas de GB) e ficava diluído no total de
/// "Project Builds", sem indicar de onde vinha o peso. Tudo aqui é reconstruível
/// com `cargo build` — o próprio cargo marca o diretório com `CACHEDIR.TAG`.
///
/// Além de `~/Projects`, cobre os `CARGO_TARGET_DIR` que instaladores guardam em
/// pastas ocultas da home (`~/.vintagelightbox/target-gpui`, 11 GB), sem manifesto
/// ao lado e nem sempre chamados "target".
final class RustTargetsCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .rustTargets

    /// Raiz varrida em busca de crates. Mesma convenção do `ProjectCleaningService`.
    private let projectRoot: String
    private let home: String

    /// Produção inclui todo cache não vazio; testes podem ajustar o limite.
    private let minimumSize: Int64

    /// Caches sem manifesto e pontos de montagem mantêm o caminho pela Lixeira.
    /// Projetos resolvidos pelo Cargo usam cargo clean (remoção definitiva).
    private let useTrash: Bool

    /// Pasta onde o Claude Code guarda os scratchpads das sessões
    /// (`claude-<uid>/<projeto>/<sessão>/scratchpad`). Um `CARGO_TARGET_DIR`
    /// posto ali passa de 20 GB e fica para trás quando a sessão acaba.
    private let agentTempRoot: String

    /// Quanto tempo um target de worktree ou scratchpad precisa ficar sem build.
    private let agentIdleInterval: TimeInterval

    /// Por quanto tempo sem build ainda vale guardar um cache: o que serve de
    /// fonte para worktrees novas e o de um workspace que não existe mais.
    private let retentionInterval: TimeInterval

    /// Pastas ocultas dentro de um projeto que guardam worktrees de agentes.
    static let worktreeContainers: Set<String> = [".claude", ".codex", ".worktrees"]

    /// Variáveis extras para o Cargo (testes isolam o `CARGO_HOME`).
    private let cargoEnvironment: [String: String]

    init(useTrash: Bool = true, projectRoot: String = "~/Projects", home: String = NSHomeDirectory(), minimumSize: Int64 = 0,
         agentTempRoot: String = "/private/tmp/claude-\(getuid())", agentIdleInterval: TimeInterval = 3600,
         retentionInterval: TimeInterval = 14 * 24 * 3600,
         cargoEnvironment: [String: String] = [:]) {
        self.cargoEnvironment = cargoEnvironment
        self.useTrash = useTrash
        self.projectRoot = projectRoot
        self.home = home
        self.minimumSize = minimumSize
        self.agentTempRoot = URL(fileURLWithPath: agentTempRoot).resolvingSymlinksInPath().path
        self.agentIdleInterval = agentIdleInterval
        self.retentionInterval = retentionInterval
    }

    struct TargetPlan: Sendable {
        let path: String
        /// Diretório de build separado do mesmo workspace (`build.build-dir`,
        /// Cargo 1.91+): com `build-dir = "{cargo-cache-home}/build/{workspace-path-hash}"`
        /// deps, incremental e build scripts — quase todo o peso — ficam em
        /// `~/.cargo/build/<hash>` e o `target/` só guarda os produtos finais. As duas
        /// pastas são um item só: medidas juntas, um `cargo clean` para ambas e
        /// nenhuma apagada se a outra estiver com build em andamento.
        let buildPath: String?
        let displayName: String
        /// Nil para caches sem manifesto: mantêm a limpeza reversível anterior.
        let manifestPath: String?
        let workingDirectory: String?
        let usesCargoClean: Bool
        /// O mesmo workspace em todas as worktrees de um repositório. Nil fora do
        /// Git ou quando o repositório não tem worktrees.
        let sharedWorkspace: String?

        init(path: String, buildPath: String? = nil, displayName: String, manifestPath: String?, workingDirectory: String?,
             usesCargoClean: Bool = true, sharedWorkspace: String? = nil) {
            self.sharedWorkspace = sharedWorkspace
            self.path = path
            self.buildPath = buildPath == path ? nil : buildPath
            self.displayName = displayName
            self.manifestPath = manifestPath
            self.workingDirectory = workingDirectory
            self.usesCargoClean = manifestPath != nil && usesCargoClean
        }

        /// O `target/` e, se houver, o diretório de build separado.
        var paths: [String] { [path] + (buildPath.map { [$0] } ?? []) }
    }

    /// Por que um cache achado fica fora da limpeza. Aparece na dica da
    /// categoria: sem isso o `~/.cargo/build` parecia não existir.
    enum KeepReason: Sendable, Equatable {
        /// O cache mais recente de um repositório com worktrees (as novas copiam dele).
        case worktreeSource
        /// Worktree com build há menos de `agentIdleInterval`: uma sessão pode estar nela.
        case recentWorktreeBuild
        /// `~/.cargo/build/<hash>` sem workspace conhecido, com build há menos
        /// de `retentionInterval`: pode ser de um projeto fora da raiz varrida.
        case unclaimedRecent(lastBuild: Date)
    }

    struct KeptPlan: Sendable {
        let paths: [String]
        let displayName: String
        let reason: KeepReason
    }

    struct Discovery: Sendable {
        var plans: [TargetPlan]
        var kept: [KeptPlan]
    }

    private struct CargoMetadata: Decodable {
        let workspace_root: String
        let target_directory: String
        let build_directory: String?
        let packages: [CargoPackage]
    }

    private struct CargoPackage: Decodable {
        let manifest_path: String
        let targets: [CargoTarget]
    }

    private struct CargoTarget: Decodable {
        let src_path: String
    }

    /// Um `target/` do cargo já medido.
    private struct Candidate {
        let plan: TargetPlan
        var path: String { plan.path }
        var displayName: String { plan.displayName }
        let size: Int64
        /// Tamanho de cada pasta do plano (`target/` e build-dir).
        let pathSizes: [(String, Int64)]
    }

    // MARK: - Descoberta

    /// Resolve as saídas dos manifestos sob projectRoot usando o Cargo.
    /// Compartilhado por `scan` e `clean` para os dois nunca divergirem.
    ///
    /// A varredura de diretórios bloqueia, então roda fora do pool cooperativo; os
    /// tamanhos são medidos em lote, atrás do `duGate` global.
    private func findTargets(progress: (@Sendable (String) -> Void)?, measuringKept: Bool = false)
        async -> (candidates: [Candidate], kept: [(plan: KeptPlan, size: Int64)]) {
        let discovery = await runBlockingCancellable { flag in self.discover(cancellation: flag) }
        let found = discovery.plans
        let kept = measuringKept ? discovery.kept : []
        let paths = found.flatMap(\.paths) + kept.flatMap(\.paths)
        progress?(String(localized: "Measuring \(paths.count) paths…"))
        let sizes = await fileHelper.sizesOfDirectoriesAsync(atPaths: paths)
        let candidates = found.compactMap { plan in
            let pathSizes = plan.paths.map { ($0, sizes[$0] ?? 0) }
            let size = pathSizes.reduce(Int64(0)) { $0 + $1.1 }
            return size > minimumSize ? Candidate(plan: plan, size: size, pathSizes: pathSizes) : nil
        }.sorted { $0.size > $1.size }
        let measuredKept = kept.map { plan in (plan, plan.paths.reduce(Int64(0)) { $0 + (sizes[$1] ?? 0) }) }
            .filter { $0.1 > minimumSize }
            .sorted { $0.1 > $1.1 }
        return (candidates, measuredKept)
    }

    /// Descobre manifestos, incluindo membros de workspaces e projetos Tauri.
    /// Não segue links nem percorre caches/saídas de build ou dependências.
    static func projectManifests(under root: String, cancellation: CancellationFlag? = nil) -> [String] {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: URL(fileURLWithPath: root),
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]) else { return [] }
        let excluded: Set<String> = ["target", "node_modules", "Pods", "DerivedData", "dist", "build", "vendor"]
        var manifests: [String] = []
        let rootManifest = URL(fileURLWithPath: root).appendingPathComponent("Cargo.toml")
        if isRegularFile(rootManifest) { manifests.append(rootManifest.path) }
        while let url = walker.nextObject() as? URL {
            if cancellation?.isCancelled == true { break }
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                walker.skipDescendants()
            } else if values?.isDirectory == true {
                // Pastas ocultas ficam de fora, menos as que guardam worktrees de
                // agentes (`.claude/worktrees`, `.codex/worktrees`): cada uma é
                // uma cópia do projeto com o próprio `target/`.
                // Também entram as worktrees do Git guardadas em pasta oculta
                // (`RecordarFotos/.wt-vlb-projetor-63`): sem isso o build-dir
                // delas fica sem dono e some da lista por 14 dias.
                let hiddenSkipped = name.hasPrefix(".") && !worktreeContainers.contains(name) && !isGitWorktree(url.path)
                if hiddenSkipped || excluded.contains(name) || isCargoTargetDirectory(url.path) { walker.skipDescendants() }
            } else if name == "Cargo.toml", isRegularFile(url) {
                manifests.append(url.path)
            }
        }
        return Array(Set(manifests.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })).sorted()
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values?.isRegularFile == true && values?.isSymbolicLink != true
    }

    /// Sem shell, no diretório do manifesto: assim o Cargo lê .cargo/config.toml
    /// e rust-toolchain.toml do projeto, sem instalar toolchains ou baixar crates.
    func runCargo(_ arguments: [String], at directory: String, timeout: TimeInterval = 20,
                  cancellation: CancellationFlag? = nil) -> (output: String, error: String, exitCode: Int32) {
        shell.run("/usr/bin/env", ["cargo"] + arguments, timeout: timeout,
                  cancellation: cancellation, workingDirectory: URL(fileURLWithPath: directory),
                  environment: cargoEnvironment.merging(["RUSTUP_AUTO_INSTALL": "0"]) { _, fixed in fixed })
    }

    func discoverTargetDirectories(cancellation: CancellationFlag? = nil) -> [TargetPlan] {
        discover(cancellation: cancellation).plans
    }

    /// O que limpar e o que fica de fora, com o motivo.
    func discover(cancellation: CancellationFlag? = nil) -> Discovery {
        guard cancellation?.isCancelled != true else { return Discovery(plans: [], kept: []) }
        let root = fileHelper.expandPath(projectRoot)
        var found: [TargetPlan] = []
        for manifest in Self.projectManifests(under: root, cancellation: cancellation) {
            if cancellation?.isCancelled == true { break }
            let directory = (manifest as NSString).deletingLastPathComponent
            let result = runCargo(["metadata", "--no-deps", "--offline", "--format-version", "1", "--manifest-path", manifest], at: directory, cancellation: cancellation)
            if result.exitCode == 0,
               let metadata = try? JSONDecoder().decode(CargoMetadata.self, from: Data(result.output.utf8)) {
                let workspace = URL(fileURLWithPath: metadata.workspace_root).resolvingSymlinksInPath().path
                // Exige uma marca do Cargo ou a impressão de builds antigos.
                // Fontes e ancestrais do workspace nunca são saídas geradas.
                let valid = [metadata.target_directory, metadata.build_directory].compactMap { $0 }.map {
                    URL(fileURLWithPath: $0).resolvingSymlinksInPath().path
                }.filter { canonical in
                    !ScanResult.containsPath(workspace, in: canonical)
                        && !Self.containsSources(canonical, metadata: metadata)
                        && (Self.hasCargoCacheTag(canonical) || Self.isLegacyCargoCache(canonical))
                }
                if let path = valid.first {
                    // `cargo clean` só cobre as duas pastas juntas se ambas forem do Cargo novo.
                    let tagged = valid.allSatisfy { Self.hasCargoCacheTag($0) }
                    // Só o build-dir (`~/.cargo/build/<hash>`): o nome é o do workspace.
                    let name = ScanResult.containsPath(path, in: root) || !ScanResult.containsPath(workspace, in: root)
                        ? Self.displayPath(path, under: root)
                        : Self.displayPath(workspace, under: root) + " → " + (path as NSString).abbreviatingWithTildeInPath
                    found.append(TargetPlan(path: path, buildPath: valid.dropFirst().first,
                                            displayName: name,
                                            manifestPath: manifest, workingDirectory: directory, usesCargoClean: tagged,
                                            sharedWorkspace: Self.sharedWorkspace(of: workspace)))
                }
            } else {
                // Cargo ausente/toolchain indisponível: ainda reconhece o target
                // convencional por suas duas marcas, sem adivinhar configs TOML.
                let path = (directory as NSString).appendingPathComponent("target")
                if Self.isCargoTargetDirectory(path) {
                    found.append(TargetPlan(path: path, displayName: Self.displayPath(path, under: root),
                                            manifestPath: nil, workingDirectory: nil))
                }
                logger.log("Não foi possível consultar Cargo metadata em \(directory): \(result.error)", level: .debug)
            }
        }
        guard cancellation?.isCancelled != true else { return Discovery(plans: [], kept: []) }
        var kept: [KeptPlan] = []
        found += Self.hiddenCargoTargets(inHome: home).map {
            TargetPlan(path: $0.path, displayName: $0.displayName, manifestPath: nil, workingDirectory: nil)
        }
        guard cancellation?.isCancelled != true else { return Discovery(plans: [], kept: []) }
        found += Self.fingerprintedTargets(under: agentTempRoot, maxDepth: 6).map {
            TargetPlan(path: $0, displayName: Self.displayPath($0, under: (agentTempRoot as NSString).deletingLastPathComponent),
                       manifestPath: nil, workingDirectory: nil)
        }
        // `{cargo-cache-home}/build/<hash>` de um workspace apagado sem `cargo clean`:
        // nenhum manifesto aponta mais para ele.
        let cargoHome = cargoEnvironment["CARGO_HOME"] ?? (home as NSString).appendingPathComponent(".cargo")
        let known = Set(found.flatMap(\.paths).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })
        for path in Self.unclaimedBuildDirectories(cargoHome: cargoHome, known: known) {
            let lastBuild = Self.lastUse(path)
            if lastBuild < Date().addingTimeInterval(-retentionInterval) {
                found.append(TargetPlan(path: path, displayName: (path as NSString).abbreviatingWithTildeInPath,
                                        manifestPath: nil, workingDirectory: nil))
            } else {
                kept.append(KeptPlan(paths: [path], displayName: (path as NSString).abbreviatingWithTildeInPath,
                                     reason: .unclaimedRecent(lastBuild: lastBuild)))
            }
        }
        // Uma worktree nova copia as dependências já compiladas do cache mais
        // recente do repositório; sem ele, cada uma compila tudo do zero.
        let sources = Self.worktreeSources(among: found, usedWithin: retentionInterval)
        kept += found.filter { sources.contains($0.path) }
            .map { KeptPlan(paths: $0.paths, displayName: $0.displayName, reason: .worktreeSource) }
        found.removeAll { sources.contains($0.path) }
        for path in sources { logger.log("Mantido \(path): fonte das dependências de worktrees novas", level: .info) }
        // Worktrees e scratchpads de agentes costumam estar em uso por uma
        // sessão aberta: entre um build e outro o lock do cargo está livre,
        // então só entra o que ficou parado por `agentIdleInterval`.
        let canonicalRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        found.removeAll { plan in
            let inAgentArea = ScanResult.containsPath(plan.path, in: agentTempRoot)
                || Self.isInsideWorktreeContainer(plan.path, under: canonicalRoot)
                || Self.isInsideWorktreeContainer(plan.path, under: home)
            let busy = inAgentArea && plan.paths.contains { Self.wasUsedRecently($0, within: agentIdleInterval) }
            if busy { kept.append(KeptPlan(paths: plan.paths, displayName: plan.displayName, reason: .recentWorktreeBuild)) }
            return busy
        }
        // Um workspace compartilha o target entre todos os membros.
        var unique: [String: TargetPlan] = [:]
        for plan in found {
            let canonical = URL(fileURLWithPath: plan.path).resolvingSymlinksInPath().path
            if unique[canonical] == nil || unique[canonical]?.manifestPath == nil {
                unique[canonical] = plan
            }
        }
        // Um workspace com vários membros aparece uma vez também entre os guardados.
        var keptUnique: [String: KeptPlan] = [:]
        for plan in kept where keptUnique[plan.paths[0]] == nil { keptUnique[plan.paths[0]] = plan }
        return Discovery(plans: unique.values.sorted { $0.path < $1.path },
                         kept: keptUnique.values.sorted { $0.paths[0] < $1.paths[0] })
    }

    /// Identifica o workspace pelo repositório e pela posição dentro dele, igual
    /// no checkout principal e em cada worktree. Lê o `.git` direto, sem chamar o Git.
    static func sharedWorkspace(of workspace: String) -> String? {
        let fileManager = FileManager.default
        var root = URL(fileURLWithPath: workspace).resolvingSymlinksInPath().path
        while root != "/", !fileManager.fileExists(atPath: (root as NSString).appendingPathComponent(".git")) {
            root = (root as NSString).deletingLastPathComponent
        }
        guard root != "/" else { return nil }
        var common = (root as NSString).appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        fileManager.fileExists(atPath: common, isDirectory: &isDirectory)
        if !isDirectory.boolValue {
            // Worktree: `gitdir: <repositório>/.git/worktrees/<nome>`.
            guard let link = try? String(contentsOfFile: common, encoding: .utf8), link.hasPrefix("gitdir: ") else { return nil }
            let gitDir = link.dropFirst("gitdir: ".count).trimmingCharacters(in: .whitespacesAndNewlines) as NSString
            let container = gitDir.deletingLastPathComponent as NSString
            guard container.lastPathComponent == "worktrees" else { return nil }
            common = URL(fileURLWithPath: container.deletingLastPathComponent).resolvingSymlinksInPath().path
        }
        guard !subdirectories(of: (common as NSString).appendingPathComponent("worktrees")).isEmpty else { return nil }
        let canonical = URL(fileURLWithPath: workspace).resolvingSymlinksInPath().path
        return common + "|" + canonical.dropFirst(root.count)
    }

    /// O cache usado por último de cada workspace com worktrees, se ainda recente.
    static func worktreeSources(among plans: [TargetPlan], usedWithin interval: TimeInterval) -> Set<String> {
        let groups = Dictionary(grouping: plans.filter { $0.sharedWorkspace != nil }, by: { $0.sharedWorkspace ?? "" })
        let cutoff = Date().addingTimeInterval(-interval)
        return Set(groups.values.compactMap { group in
            let newest = group.map { ($0.path, $0.paths.map(lastUse).max() ?? .distantPast) }.max { $0.1 < $1.1 }
            guard let newest, newest.1 >= cutoff else { return nil }
            return newest.0
        })
    }

    /// Pastas `build/<2 hex>/<14 hex>` do Cargo que nenhum workspace conhecido usa
    /// e sem build há `interval`. O prazo cobre projetos fora da raiz varrida.
    static func orphanBuildDirectories(cargoHome: String, known: Set<String>, idleFor interval: TimeInterval) -> [String] {
        unclaimedBuildDirectories(cargoHome: cargoHome, known: known).filter { !wasUsedRecently($0, within: interval) }
    }

    /// Pastas `build/<2 hex>/<14 hex>` do Cargo que nenhum workspace conhecido usa.
    static func unclaimedBuildDirectories(cargoHome: String, known: Set<String>) -> [String] {
        func isHash(_ path: String, length: Int) -> Bool {
            let name = (path as NSString).lastPathComponent
            return name.count == length && name.allSatisfy(\.isHexDigit)
        }
        return subdirectories(of: (cargoHome as NSString).appendingPathComponent("build"))
            .filter { isHash($0, length: 2) }
            .flatMap { subdirectories(of: $0) }
            .filter { path in
                isHash(path, length: 14) && isCargoTargetDirectory(path)
                    && !known.contains(URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
            }
    }

    private static func containsSources(_ path: String, metadata: CargoMetadata) -> Bool {
        let sources = metadata.packages.flatMap { [$0.manifest_path] + $0.targets.map(\.src_path) }
        return sources.contains {
            ScanResult.containsPath(URL(fileURLWithPath: $0).resolvingSymlinksInPath().path, in: path)
        }
    }

    private static func displayPath(_ path: String, under root: String) -> String {
        let canonicalRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        return ScanResult.containsPath(path, in: canonicalRoot) ? String(path.dropFirst(canonicalRoot.count + 1)) : path
    }

    /// `target/` do cargo em pastas ocultas da home: `~/.algo` ou `~/.algo/qualquer`.
    /// Sem `Cargo.toml` ao lado nem nome fixo, a identificação vem do que o cargo
    /// grava: `CACHEDIR.TAG` dele + `.rustc_info.json`. Só a tag não basta, porque
    /// `~/.cargo/registry` também a tem e é outro cache (categoria Cargo/Rust).
    ///
    /// Desce até `hiddenDepth` níveis: as worktrees de agentes ficam mais fundo
    /// (`~/.codex/worktrees/<nome>/target`, `…/<nome>/crates/x/target`).
    static func hiddenCargoTargets(inHome home: String, hiddenDepth: Int = 5) -> [(path: String, displayName: String)] {
        // `.Trash` guarda o que o próprio app já mandou para a Lixeira; os demais
        // são caches enormes de ferramentas que nunca guardam um `target/`.
        let skipped: Set<String> = [".Trash", ".cargo", ".rustup", ".npm", ".nvm", ".gradle", ".m2", ".pub-cache", ".git"]
        let hiddenFolders = subdirectories(of: home).filter {
            let name = ($0 as NSString).lastPathComponent
            return name.hasPrefix(".") && !skipped.contains(name)
        }
        return hiddenFolders.flatMap { folder in
            fingerprintedTargets(under: folder, maxDepth: hiddenDepth).map {
                ($0, String($0.dropFirst(home.count + (home.hasSuffix("/") ? 0 : 1))))
            }
        }
    }

    /// Diretórios do cargo (`.rustc_info.json` + `CACHEDIR.TAG` ou impressão
    /// legada) em `folder` ou abaixo dele, até `maxDepth` níveis. Não segue
    /// links, não entra em dependências e para de descer ao achar um target.
    static func fingerprintedTargets(under folder: String, maxDepth: Int) -> [String] {
        let excluded: Set<String> = ["node_modules", ".git", ".build", "Pods", "DerivedData"]
        if isCargoTargetDirectory(folder) { return [folder] }
        guard maxDepth > 0 else { return [] }
        return subdirectories(of: folder)
            .filter { !excluded.contains(($0 as NSString).lastPathComponent) }
            .flatMap { fingerprintedTargets(under: $0, maxDepth: maxDepth - 1) }
    }

    private static func subdirectories(of path: String) -> [String] {
        let fileManager = FileManager.default
        return ((try? fileManager.contentsOfDirectory(atPath: path)) ?? []).compactMap { name in
            let child = (path as NSString).appendingPathComponent(name)
            // Sem seguir symlinks: o alvo pode estar em qualquer lugar do disco.
            let type = try? fileManager.attributesOfItem(atPath: child)[.type] as? FileAttributeType
            return type == .typeDirectory ? child : nil
        }.sorted()
    }

    /// `path` está numa worktree dentro de `root`: de agente (`root/…/.claude/…`)
    /// ou qualquer checkout cujo `.git` é um arquivo (`git worktree add`), como
    /// `.wt-<nome>` ou `<repo>-worktrees/<nome>`.
    static func isInsideWorktreeContainer(_ path: String, under root: String) -> Bool {
        guard ScanResult.containsPath(path, in: root) else { return false }
        var current = root
        for component in path.dropFirst(root.count).split(separator: "/") {
            if worktreeContainers.contains(String(component)) { return true }
            current = (current as NSString).appendingPathComponent(String(component))
            if isGitWorktree(current) { return true }
        }
        return false
    }

    /// Checkout criado por `git worktree add`: o `.git` dele é um arquivo
    /// `gitdir: …`, não uma pasta.
    static func isGitWorktree(_ directory: String) -> Bool {
        isRegularFile(URL(fileURLWithPath: directory).appendingPathComponent(".git"))
    }

    /// Houve build no target há menos de `interval`? Olha só as pastas que o
    /// cargo reescreve a cada compilação (o próprio target, cada perfil e seus
    /// `deps`/`.fingerprint`/`incremental`), sem percorrer milhões de arquivos.
    static func wasUsedRecently(_ path: String, within interval: TimeInterval) -> Bool {
        lastUse(path) >= Date().addingTimeInterval(-interval)
    }

    static func lastUse(_ path: String) -> Date {
        func modified(_ candidate: String) -> Date {
            (try? FileManager.default.attributesOfItem(atPath: candidate))?[.modificationDate] as? Date ?? .distantPast
        }
        let profiles = subdirectories(of: path)
        let inner = profiles.flatMap { profile in
            ["deps", ".fingerprint", "incremental", "build"].map { (profile as NSString).appendingPathComponent($0) }
        }
        // Um build que só refaz crates já conhecidos não mexe nas pastas de cima,
        // mas abre uma sessão nova em `incremental/<crate>`.
        let sessions = profiles.flatMap { subdirectories(of: ($0 as NSString).appendingPathComponent("incremental")) }
        return ([path] + profiles + inner + sessions).map(modified).max() ?? .distantPast
    }

    private static func isCargoTargetDirectory(_ path: String) -> Bool {
        let fileManager = FileManager.default
        let directory = path as NSString
        return fileManager.fileExists(atPath: directory.appendingPathComponent(".rustc_info.json")) && (hasCargoCacheTag(path) || isLegacyCargoCache(path))
    }

    private static func hasCargoCacheTag(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true,
              let tag = try? String(contentsOf: url.appendingPathComponent("CACHEDIR.TAG"), encoding: .utf8) else { return false }
        return tag.hasPrefix("Signature: 8a477f597d28d172789f06886806bc55") && tag.contains("created by cargo")
    }

    /// Builds feitos por Cargo antigo ou dentro de contêineres podem não ter
    /// CACHEDIR.TAG. Não inventa a tag para contornar a proteção do Cargo novo:
    /// identifica a impressão do rustc e mantém a limpeza reversível por conteúdo.
    private static func isLegacyCargoCache(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true,
              let data = try? Data(contentsOf: url.appendingPathComponent(".rustc_info.json")),
              let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return info["rustc_fingerprint"] is NSNumber
    }

    /// O cargo protege o diretório de build com `flock(2)` em
    /// `target/<perfil>/.cargo-lock` — é o lock que produz o "Blocking waiting
    /// for file lock" dele — e, nas versões recentes, também em
    /// `.cargo-build-lock` (o único que um `cargo check` toma) e
    /// `.cargo-artifact-lock`. Se não conseguimos tomar algum deles, há um
    /// `cargo build/test` rodando e apagar o diretório agora corromperia o build
    /// em curso.
    /// Build em andamento em qualquer pasta do plano. Com build-dir, o
    /// `cargo check` só trava o `.cargo-build-lock` de `~/.cargo/build/<hash>`.
    func isBuildInProgress(_ plan: TargetPlan) -> Bool {
        plan.paths.contains { isBuildInProgress(targetPath: $0) }
    }

    func isBuildInProgress(targetPath: String) -> Bool {
        let fileManager = FileManager.default
        let profiles = (try? fileManager.contentsOfDirectory(atPath: targetPath)) ?? []

        let lockPaths = ([""] + profiles).flatMap { profile in
            [".cargo-lock", ".cargo-build-lock", ".cargo-artifact-lock"].map { lock in
                ((targetPath as NSString).appendingPathComponent(profile) as NSString).appendingPathComponent(lock)
            }
        }

        for lockPath in lockPaths {
            guard fileManager.fileExists(atPath: lockPath) else { continue }

            let descriptor = open(lockPath, O_RDONLY)
            guard descriptor >= 0 else { return true }
            defer { close(descriptor) }

            if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
                return true
            }
            // Conseguimos o lock: ninguém está construindo. Devolve na hora.
            flock(descriptor, LOCK_UN)
        }

        return false
    }

    // MARK: - CleaningService

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        logger.log("Iniciando escaneamento de targets Rust", level: .info)
        progress?(String(localized: "Scanning Rust projects…"))

        let (candidates, kept) = await findTargets(progress: progress, measuringKept: true)
        let available = candidates.filter { !isBuildInProgress($0.plan) }
        let pathSizes = Dictionary(available.flatMap(\.pathSizes), uniquingKeysWith: max)
        let totalSize = pathSizes.values.reduce(Int64(0), +)

        let mounts = candidates.isEmpty ? [:] : await dockerMountPoints()
        let items = candidates.map { candidate -> String in
            var note = candidate.plan.usesCargoClean ? " — cargo clean" : ""
            if candidate.plan.manifestPath != nil, !candidate.plan.usesCargoClean {
                note = String(localized: " — legacy cache (Trash)")
            }
            if let buildPath = candidate.plan.buildPath {
                note += " + build-dir \((buildPath as NSString).abbreviatingWithTildeInPath)"
            }
            if isBuildInProgress(candidate.plan) {
                note = " — build running, will be skipped"
            } else if let container = mounts[candidate.path] {
                note = " — Docker mount point (\(container)), contents only"
            }
            return "\(candidate.displayName) (\(fileHelper.formatBytes(candidate.size)))\(note)"
        }

        logger.log(
            "Escaneamento de targets Rust concluído: \(fileHelper.formatBytes(totalSize)) em \(candidates.count) projeto(s)",
            level: .info
        )

        var result = ScanResult(
            category: category,
            estimatedSize: totalSize,
            itemCount: candidates.count,
            items: items,
            pathSizes: pathSizes
        )
        result.keptSize = kept.reduce(Int64(0)) { $0 + $1.size }
        result.keptItems = kept.map { Self.keptDescription($0.plan, size: fileHelper.formatBytes($0.size)) }
        return result
    }

    func clean() async -> CleaningResult {
        let startTime = Date()
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []

        logger.log("Iniciando limpeza de targets Rust", level: .info)

        let candidates = await findTargets(progress: nil).candidates
        let mounts = candidates.isEmpty ? [:] : await dockerMountPoints()

        for candidate in candidates {
            if isBuildInProgress(candidate.plan) {
                errors.append(String(localized: "Skipped \(candidate.displayName): a Cargo build is running"))
                logger.log("Pulando \(candidate.path): build do cargo em andamento", level: .warning)
                continue
            }

            if let container = mounts[candidate.path] {
                logger.log(
                    "\(candidate.path) é ponto de montagem do contêiner \(container); limpando só o conteúdo",
                    level: .info
                )
            }

            // Projetos validados usam Cargo. Em pontos de montagem Docker e
            // caches sem manifesto, preserva a pasta e esvazia só seu conteúdo.
            let path = candidate.path
            let buildPath = candidate.plan.buildPath
            let failures: [String]
            if candidate.plan.usesCargoClean, let manifest = candidate.plan.manifestPath, let directory = candidate.plan.workingDirectory, mounts[path] == nil {
                let result = await runBlockingCancellable { flag in
                    self.cleanWithCargo(targetPath: path, buildPath: buildPath, manifestPath: manifest,
                                        workingDirectory: directory, cancellation: flag)
                }
                failures = result.exitCode == 0 ? [] : [result.error]
            } else {
                // Os legados com manifesto continuam sendo validados pelo Cargo,
                // mas não precisam da tag que só versões novas passaram a gravar.
                if let manifest = candidate.plan.manifestPath, let directory = candidate.plan.workingDirectory {
                    let plan = candidate.plan
                    let valid = await runBlockingCancellable { flag in
                        plan.paths.allSatisfy {
                            self.validatedCargoOutput($0, manifestPath: manifest, workingDirectory: directory, cancellation: flag)
                        }
                    }
                    if !valid {
                        errors.append(String(localized: "Could not validate Cargo output for \(candidate.displayName)"))
                        continue
                    }
                }
                let paths = candidate.plan.paths
                failures = await runBlocking { paths.flatMap { self.emptyDirectory(atPath: $0) } }
            }
            var remaining: Int64 = 0
            for remainingPath in candidate.plan.paths {
                remaining += await fileHelper.sizeOfDirectoryAsync(atPath: remainingPath)
            }
            let freed = max(0, candidate.size - remaining)
            bytesRemoved += freed

            if failures.isEmpty {
                filesRemoved += 1
                logger.log("Esvaziado target Rust: \(candidate.path)", level: .info)
            } else {
                errors.append(
                    String(localized: "Partially cleaned \(candidate.displayName): \(failures.count) item(s) could not be removed")
                )
                for failure in failures {
                    logger.log("Falha ao remover \(failure)", level: .error)
                }
            }
        }

        return CleaningResult(
            category: category,
            bytesRemoved: bytesRemoved,
            filesRemoved: filesRemoved,
            errors: errors,
            executionTime: Date().timeIntervalSince(startTime),
            success: errors.isEmpty
        )
    }

    /// Linha da dica da categoria para um cache guardado.
    static func keptDescription(_ plan: KeptPlan, size: String) -> String {
        let name = plan.displayName
        switch plan.reason {
        case .worktreeSource:
            return String(localized: "\(name) (\(size)) — source of the compiled dependencies for new worktrees")
        case .recentWorktreeBuild:
            return String(localized: "\(name) (\(size)) — worktree built in the last hour")
        case let .unclaimedRecent(lastBuild):
            let when = lastBuild.formatted(.relative(presentation: .named))
            return String(localized: "\(name) (\(size)) — no project found, last build \(when); cleaned after 14 days without a build")
        }
    }

    /// Fixa os dois diretórios de saída no alvo medido. Uma configuração de
    /// build-dir separada ou alterada após o scan não amplia a exclusão.
    /// Sem `buildPath`, o build-dir é fixado no próprio `targetPath`.
    func cleanWithCargo(targetPath: String, buildPath: String? = nil, manifestPath: String, workingDirectory: String,
                        cancellation: CancellationFlag? = nil) -> (output: String, error: String, exitCode: Int32) {
        let target = URL(fileURLWithPath: targetPath).resolvingSymlinksInPath().path
        let build = URL(fileURLWithPath: buildPath ?? targetPath).resolvingSymlinksInPath().path
        let outputs = Array(Set([target, build]))
        guard outputs.allSatisfy({ Self.hasCargoCacheTag($0) && !isBuildInProgress(targetPath: $0) }) else {
            return ("", "Cargo cache is unavailable or a build is running", -1)
        }
        guard outputs.allSatisfy({
            validatedCargoOutput($0, manifestPath: manifestPath, workingDirectory: workingDirectory, cancellation: cancellation)
        }) else {
            return ("", "Could not validate Cargo output without source files", -1)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let quoted = String(decoding: (try? encoder.encode(build)) ?? Data(), as: UTF8.self)
        return runCargo(["clean", "--offline", "--manifest-path", manifestPath, "--target-dir", target,
                         "--config", "build.build-dir=" + quoted], at: workingDirectory, timeout: 300, cancellation: cancellation)
    }

    private func validatedCargoOutput(_ path: String, manifestPath: String, workingDirectory: String,
                                      cancellation: CancellationFlag? = nil) -> Bool {
        let result = runCargo(["metadata", "--no-deps", "--offline", "--format-version", "1", "--manifest-path", manifestPath],
                              at: workingDirectory, cancellation: cancellation)
        guard result.exitCode == 0,
              let metadata = try? JSONDecoder().decode(CargoMetadata.self, from: Data(result.output.utf8)) else { return false }
        let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let workspace = URL(fileURLWithPath: metadata.workspace_root).resolvingSymlinksInPath().path
        return !ScanResult.containsPath(workspace, in: canonical) && !Self.containsSources(canonical, metadata: metadata)
    }

    // MARK: - Remoção

    /// Remove cada item dentro de `path`, mantendo a própria pasta. Prefere a
    /// Lixeira e cai para remoção definitiva só se ela recusar. Devolve os
    /// caminhos que não puderam ser removidos.
    func emptyDirectory(atPath path: String) -> [String] {
        var failures: [String] = []
        let fileManager = FileManager.default
        // Inclui ocultos (`.rustc_info.json`, `.cargo-lock`…).
        let children = (try? fileManager.contentsOfDirectory(atPath: path)) ?? []

        for child in children {
            let childPath = (path as NSString).appendingPathComponent(child)
            if useTrash, fileHelper.trashItem(atPath: childPath) { continue }
            do {
                try fileHelper.removeItem(atPath: childPath)
            } catch {
                failures.append(childPath)
            }
        }
        return failures
    }

    // MARK: - Docker

    /// Caminhos do Mac que servem de ponto de montagem para contêineres em
    /// execução → nome do contêiner. Vazio se o Docker não estiver rodando.
    private func dockerMountPoints() async -> [String: String] {
        await runBlocking {
            let ids = self.shell.run("/usr/bin/env", ["docker", "ps", "-q"], timeout: 15)
            let containerIds = ids.output.split(whereSeparator: \.isNewline).map(String.init)
            guard ids.exitCode == 0, !containerIds.isEmpty else { return [:] }

            let format = "{{$n := .Name}}{{range .Mounts}}{{$n}}|{{.Type}}|{{.Source}}|{{.Destination}}\n{{end}}"
            let inspect = self.shell.run(
                "/usr/bin/env",
                ["docker", "inspect", "--format", format] + containerIds,
                timeout: 15
            )
            guard inspect.exitCode == 0 else { return [:] }
            return Self.hostMountPoints(fromInspect: inspect.output)
        }
    }

    /// Interpreta linhas `nome|tipo|origem|destino` do `docker inspect` e devolve
    /// os caminhos do Mac sobre os quais o Docker monta algo. Função pura (testável).
    ///
    /// Um volume montado em `/app/target` com o projeto em bind mount
    /// `~/proj:/app` cai em `~/proj/target` no Mac — é a pasta que o Docker
    /// precisa manter. A origem de bind mounts às vezes vem com o prefixo
    /// `/host_mnt` da VM, que é removido.
    static func hostMountPoints(fromInspect output: String) -> [String: String] {
        struct Mount {
            let container: String
            let type: String
            let source: String
            let destination: String
        }

        let mounts: [Mount] = output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 4 else { return nil }
            var source = fields[2]
            if source.hasPrefix("/host_mnt/") { source.removeFirst("/host_mnt".count) }
            let container = fields[0].hasPrefix("/") ? String(fields[0].dropFirst()) : fields[0]
            return Mount(container: container, type: fields[1], source: source, destination: fields[3])
        }

        var result: [String: String] = [:]
        for bind in mounts where bind.type == "bind" {
            for other in mounts where other.container == bind.container && other.destination != bind.destination {
                let prefix = bind.destination.hasSuffix("/") ? bind.destination : bind.destination + "/"
                guard other.destination.hasPrefix(prefix) else { continue }
                let relative = String(other.destination.dropFirst(prefix.count))
                result[(bind.source as NSString).appendingPathComponent(relative)] = bind.container
            }
        }
        return result
    }
}
