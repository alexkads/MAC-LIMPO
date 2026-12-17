import Foundation

/// Limpa os diretórios `target/` gerados pelo Cargo nos projetos Rust.
///
/// Separado de `ProjectCleaningService` porque um único `target/` costuma ser a
/// maior pasta do disco inteiro (dezenas de GB) e ficava diluído no total de
/// "Project Builds", sem indicar de onde vinha o peso. Tudo nele é reconstruível
/// com `cargo build` — o próprio cargo marca o diretório com `CACHEDIR.TAG`.
///
/// Além das pastas de projeto (`ProjectRoots`), cobre os `CARGO_TARGET_DIR` que
/// instaladores guardam em pastas ocultas da home (`~/.<app>/target-<nome>`), sem
/// manifesto ao lado e nem sempre chamados "target", e os que ficam em `/tmp`.
final class RustTargetsCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .rustTargets

    /// Raízes varridas em busca de crates: as mesmas do `ProjectCleaningService`.
    private let fixedRoots: [String]?

    private func resolvedRoots() -> [String] {
        fixedRoots.map { $0.map { URL(fileURLWithPath: fileHelper.expandPath($0)).resolvingSymlinksInPath().path } }
            ?? ProjectRoots.current()
    }
    private let home: String

    /// Produção inclui todo cache não vazio; testes podem ajustar o limite.
    private let minimumSize: Int64

    /// Caches sem manifesto e pontos de montagem mantêm o caminho pela Lixeira.
    /// Projetos resolvidos pelo Cargo usam cargo clean (remoção definitiva).
    private let useTrash: Bool

    /// Pasta temporária onde ferramentas e agentes põem `CARGO_TARGET_DIR`
    /// descartáveis (`/tmp/<ferramenta>/…/target`). Eles ficam para trás quando a
    /// sessão acaba.
    private let tempRoot: String

    /// Quanto tempo um target de worktree ou da pasta temporária precisa ficar
    /// sem build: entre dois builds o lock do Cargo está livre.
    private let idleInterval: TimeInterval

    /// Quantos níveis abaixo de uma pasta oculta de projeto procurar worktrees
    /// do git (`.algo/worktrees/<nome>`).
    static let hiddenWorktreeDepth = 2

    /// Variáveis extras para o Cargo (testes isolam o `CARGO_HOME`).
    private let cargoEnvironment: [String: String]

    /// `projectRoot`/`projectRoots` fixam as pastas (testes); sem eles vale
    /// `ProjectRoots.current()` a cada scan.
    init(useTrash: Bool = true, projectRoot: String? = nil, projectRoots: [String]? = nil, home: String = NSHomeDirectory(),
         minimumSize: Int64 = 0,
         tempRoot: String = "/private/tmp", idleInterval: TimeInterval = 3600,
         cargoEnvironment: [String: String] = [:]) {
        self.cargoEnvironment = cargoEnvironment
        self.useTrash = useTrash
        self.fixedRoots = projectRoots ?? projectRoot.map { [$0] }
        self.home = home
        self.minimumSize = minimumSize
        self.tempRoot = URL(fileURLWithPath: tempRoot).resolvingSymlinksInPath().path
        self.idleInterval = idleInterval
    }

    struct TargetPlan: Sendable {
        let path: String
        /// Diretório de build separado do mesmo workspace dentro do projeto
        /// (`build.build-dir`, Cargo 1.91+). As duas pastas são um item só:
        /// medidas juntas, um `cargo clean` para ambas e nenhuma apagada se a
        /// outra estiver com build em andamento. O build-dir em
        /// `~/.cargo/build/<hash>` não entra neste plano: é da categoria Cargo Build Cache.
        let buildPath: String?
        /// Pastas de outra categoria cujo lock também conta como build em
        /// andamento (o `~/.cargo/build/<hash>` do mesmo workspace: um
        /// `cargo check` só trava o lock de lá).
        let lockOnlyPaths: [String]
        let displayName: String
        /// Nil para caches sem manifesto: mantêm a limpeza reversível anterior.
        let manifestPath: String?
        let workingDirectory: String?
        let usesCargoClean: Bool

        init(path: String, buildPath: String? = nil, displayName: String, manifestPath: String?, workingDirectory: String?,
             usesCargoClean: Bool = true, lockOnlyPaths: [String] = []) {
            self.lockOnlyPaths = lockOnlyPaths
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

    /// Por que um cache achado fica fora da limpeza. Aparece na dica da categoria.
    enum KeepReason: Sendable, Equatable {
        /// Worktree ou pasta temporária com build há menos de `idleInterval`:
        /// uma sessão pode estar nela.
        case recentWorktreeBuild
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

    /// Resolve as saídas dos manifestos sob as pastas de projeto usando o Cargo.
    /// Compartilhado por `scan` e `clean` para os dois nunca divergirem.
    ///
    /// A varredura de diretórios bloqueia, então roda fora do pool cooperativo; os
    /// tamanhos são medidos em lote, atrás do `duGate` global.
    private func findTargets(progress: (@Sendable (String) -> Void)?, measuringKept: Bool = false)
        async -> (candidates: [Candidate], kept: [(plan: KeptPlan, size: Int64)]) {
        let discoveryStart = Date()
        // A pessoa espera por esta lista no popover: em `.utility` o macOS
        // estrangula o I/O da busca atrás das outras categorias, que leem o
        // mesmo disco na primeira verificação.
        let discovery = await runBlockingCancellable(qos: .userInitiated) { flag in self.discover(cancellation: flag) }
        LaunchMetrics.shared.record("RustTargets.discover", seconds: Date().timeIntervalSince(discoveryStart))
        let found = discovery.plans
        let kept = measuringKept ? discovery.kept : []
        let paths = found.flatMap(\.paths) + kept.flatMap(\.paths)
        progress?(String(localized: "Measuring \(paths.count) paths…"))
        let sizesStart = Date()
        let sizes = await fileHelper.sizesOfDirectoriesAsync(atPaths: paths)
        LaunchMetrics.shared.record("RustTargets.sizes(\(paths.count))", seconds: Date().timeIntervalSince(sizesStart))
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
        nonisolated(unsafe) var manifests: [String] = []
        let rootURL = URL(fileURLWithPath: root)
        let rootManifest = rootURL.appendingPathComponent("Cargo.toml")
        if isRegularFile(rootManifest) { manifests.append(rootManifest.path) }
        // Cada pasta de primeiro nível num worker: a árvore de projetos é larga
        // e, em série, a leitura ficava esperando o disco (que outras
        // categorias também leem na primeira verificação).
        let children = (try? FileManager.default.contentsOfDirectory(
            at: rootURL, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        )) ?? []
        var folders: [URL] = []
        for url in children {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true || values?.isDirectory != true { continue }
            if !isSkippedProjectFolder(url) { folders.append(url) }
        }
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: folders.count) { index in
            if cancellation?.isCancelled == true { return }
            let found = Self.manifests(inProjectFolder: folders[index], cancellation: cancellation)
            lock.withLock { manifests += found }
        }
        return Array(Set(manifests.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })).sorted()
    }

    /// Pastas que a busca de manifestos não percorre: ocultas (menos as
    /// worktrees do git), saídas de build, dependências e o próprio `target/`.
    private static func isSkippedProjectFolder(_ url: URL) -> Bool {
        let excluded: Set<String> = ["target", "node_modules", "Pods", "DerivedData", "dist", "build", "vendor"]
        let name = url.lastPathComponent
        // Pastas ocultas ficam de fora, menos as worktrees do git: a própria
        // pasta (`.wt-feature`) ou uma pasta de qualquer ferramenta que as
        // guarda (`.algo/worktrees/<nome>`). Cada uma é uma cópia do projeto
        // com o próprio `target/`.
        let hiddenSkipped = name.hasPrefix(".") && name != ".git"
            && !isGitWorktree(url.path) && !containsGitWorktree(url.path, depth: hiddenWorktreeDepth)
            || name == ".git"
        return hiddenSkipped || excluded.contains(name) || isCargoTargetDirectory(url.path)
    }

    /// Os `Cargo.toml` em `folder` e abaixo dele. Não segue links nem percorre
    /// caches/saídas de build ou dependências.
    private static func manifests(inProjectFolder folder: URL, cancellation: CancellationFlag?) -> [String] {
        var manifests: [String] = []
        let ownManifest = folder.appendingPathComponent("Cargo.toml")
        if isRegularFile(ownManifest) { manifests.append(ownManifest.path) }
        guard let walker = FileManager.default.enumerator(at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]) else { return manifests }
        while let url = walker.nextObject() as? URL {
            if cancellation?.isCancelled == true { break }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                walker.skipDescendants()
            } else if values?.isDirectory == true {
                if isSkippedProjectFolder(url) { walker.skipDescendants() }
            } else if url.lastPathComponent == "Cargo.toml", isRegularFile(url) {
                manifests.append(url.path)
            }
        }
        return manifests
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
        let roots = resolvedRoots()
        // Um `cargo metadata` por manifesto custa ~70 ms; com centenas de
        // `Cargo.toml` (membros de workspaces, worktrees) eram mais de 80 s em
        // série. Agora rodam em paralelo e um manifesto que já apareceu como
        // membro de um workspace resolvido é pulado: o target é o mesmo.
        // As pastas ocultas da home e os scratchpads de agentes são percorridos
        // ao mesmo tempo que os projetos (eram ~20 s depois deles, em série).
        let extras = ExtraTargets()
        let extrasDone = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: extrasDone) {
            let started = Date()
            let hidden = Self.hiddenCargoTargets(inHome: self.home)
            extras.set(hidden: hidden)
            LaunchMetrics.shared.record("RustTargets.hidden", seconds: Date().timeIntervalSince(started))
        }
        DispatchQueue.global(qos: .userInitiated).async(group: extrasDone) {
            let started = Date()
            extras.set(agentTemp: Self.fingerprintedTargets(under: self.tempRoot, maxDepth: 6))
            LaunchMetrics.shared.record("RustTargets.agentTemp", seconds: Date().timeIntervalSince(started))
        }
        let walkStart = Date()
        // Cada manifesto com a pasta de projeto onde foi achado (uma só vez,
        // mesmo que as pastas se sobreponham).
        var seenManifests = Set<String>()
        var manifests: [String] = []
        var manifestRoots: [String] = []
        for root in roots {
            for manifest in Self.projectManifests(under: root, cancellation: cancellation) where seenManifests.insert(manifest).inserted {
                manifests.append(manifest)
                manifestRoots.append(root)
            }
        }
        LaunchMetrics.shared.record("RustTargets.walk(\(manifests.count))", seconds: Date().timeIntervalSince(walkStart))
        let cargoStart = Date()
        let resolution = ManifestResolution(count: manifests.count)
        // Os mais rasos primeiro: a raiz do workspace costuma estar acima dos
        // membros, e resolvê-la antes cobre todos eles de uma vez.
        let order = manifests.indices.sorted {
            (manifests[$0].split(separator: "/").count, $0) < (manifests[$1].split(separator: "/").count, $1)
        }
        let workers = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            while let index = resolution.next(in: order) {
                if cancellation?.isCancelled == true { return }
                let manifest = manifests[index]
                if resolution.isCovered(manifest) { continue }
                resolution.store(index, resolveManifest(manifest, root: manifestRoots[index], singleRoot: roots.count == 1,
                                                               cancellation: cancellation, resolution: resolution))
            }
        }
        var found = resolution.plans
        LaunchMetrics.shared.record("RustTargets.cargo(\(resolution.invocations))", seconds: Date().timeIntervalSince(cargoStart))
        extrasDone.wait()
        guard cancellation?.isCancelled != true else { return Discovery(plans: [], kept: []) }
        var kept: [KeptPlan] = []
        found += extras.hidden.map {
            TargetPlan(path: $0.path, displayName: $0.displayName, manifestPath: nil, workingDirectory: nil)
        }
        found += extras.agentTemp.map {
            TargetPlan(path: $0, displayName: ($0 as NSString).abbreviatingWithTildeInPath,
                       manifestPath: nil, workingDirectory: nil)
        }
        // O `~/.cargo/build/<hash>` é da categoria Cargo Build Cache. Aqui fica
        // só o `target/`, e o lock de lá continua valendo para ele.
        let buildRoot = cargoBuildRoot
        found = found.compactMap { plan in
            let canonical = URL(fileURLWithPath: plan.path).resolvingSymlinksInPath().path
            if ScanResult.containsPath(canonical, in: buildRoot) { return nil }
            guard let buildPath = plan.buildPath,
                  ScanResult.containsPath(URL(fileURLWithPath: buildPath).resolvingSymlinksInPath().path, in: buildRoot)
            else { return plan }
            return TargetPlan(path: plan.path, displayName: plan.displayName, manifestPath: plan.manifestPath,
                              workingDirectory: plan.workingDirectory, usesCargoClean: plan.usesCargoClean,
                              lockOnlyPaths: [buildPath])
        }
        // Worktrees (de qualquer ferramenta) e targets temporários costumam estar
        // em uso por uma sessão aberta: entre um build e outro o lock do cargo
        // está livre, então só entra o que ficou parado por `idleInterval`.
        let canonicalRoots = roots.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        found.removeAll { plan in
            let inAgentArea = ScanResult.containsPath(plan.path, in: tempRoot)
                || canonicalRoots.contains { Self.isInsideWorktreeContainer(plan.path, under: $0) }
                || Self.isInsideWorktreeContainer(plan.path, under: home)
            let busy = inAgentArea && plan.paths.contains { Self.wasUsedRecently($0, within: idleInterval) }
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

    /// O plano de um manifesto (nil se não tem saída do Cargo a limpar).
    private func resolveManifest(_ manifest: String, root: String, singleRoot: Bool, cancellation: CancellationFlag?,
                                 resolution: ManifestResolution) -> TargetPlan? {
        // Com uma raiz só o nome fica relativo a ela; com várias, `~/…`.
        let displayPath: (String) -> String = { path in
            singleRoot ? Self.displayPath(path, under: root) : (path as NSString).abbreviatingWithTildeInPath
        }
        let directory = (manifest as NSString).deletingLastPathComponent
        let result = runCargo(["metadata", "--no-deps", "--offline", "--format-version", "1", "--manifest-path", manifest], at: directory, cancellation: cancellation)
        if result.exitCode == 0,
           let metadata = try? JSONDecoder().decode(CargoMetadata.self, from: Data(result.output.utf8)) {
            let workspace = URL(fileURLWithPath: metadata.workspace_root).resolvingSymlinksInPath().path
            resolution.cover(metadata.packages.map { URL(fileURLWithPath: $0.manifest_path).resolvingSymlinksInPath().path })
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
                    ? displayPath(path)
                    : displayPath(workspace) + " → " + (path as NSString).abbreviatingWithTildeInPath
                return TargetPlan(path: path, buildPath: valid.dropFirst().first,
                                        displayName: name,
                                        manifestPath: manifest, workingDirectory: directory, usesCargoClean: tagged)
            }
        } else {
            // Cargo ausente/toolchain indisponível: ainda reconhece o target
            // convencional por suas duas marcas, sem adivinhar configs TOML.
            let path = (directory as NSString).appendingPathComponent("target")
            logger.log("Não foi possível consultar Cargo metadata em \(directory): \(result.error)", level: .debug)
            if Self.isCargoTargetDirectory(path) {
                return TargetPlan(path: path, displayName: displayPath(path),
                                  manifestPath: nil, workingDirectory: nil)
            }
        }
        return nil
    }

    /// O que as buscas paralelas (pastas ocultas, scratchpads) acharam.
    private final class ExtraTargets: @unchecked Sendable {
        private let lock = NSLock()
        private var hiddenFound: [(path: String, displayName: String)] = []
        private var agentTempFound: [String] = []

        func set(hidden: [(path: String, displayName: String)]) { lock.withLock { hiddenFound = hidden } }
        func set(agentTemp: [String]) { lock.withLock { agentTempFound = agentTemp } }
        var hidden: [(path: String, displayName: String)] { lock.withLock { hiddenFound } }
        var agentTemp: [String] { lock.withLock { agentTempFound } }
    }

    /// Resultados da resolução paralela dos manifestos, na ordem da lista.
    private final class ManifestResolution: @unchecked Sendable {
        private let lock = NSLock()
        private var results: [TargetPlan?]
        private var covered: Set<String> = []
        private var position = 0

        init(count: Int) {
            results = Array(repeating: nil, count: count)
        }

        /// O próximo índice a resolver (fila compartilhada pelos workers).
        func next(in order: [Int]) -> Int? {
            lock.withLock {
                guard position < order.count else { return nil }
                defer { position += 1 }
                return order[position]
            }
        }

        func isCovered(_ manifest: String) -> Bool {
            lock.withLock { covered.contains(manifest) }
        }

        func cover(_ manifests: [String]) {
            lock.withLock { covered.formUnion(manifests) }
        }

        func store(_ index: Int, _ plan: TargetPlan?) {
            lock.withLock {
                results[index] = plan
                invocations += 1
            }
        }

        /// Quantos `cargo metadata` rodaram (os cobertos por um workspace não contam).
        private(set) var invocations = 0

        var plans: [TargetPlan] {
            lock.withLock { results.compactMap(\.self) }
        }
    }

    /// Pastas `build/<2 hex>/<14 hex>` do Cargo (o `build-dir` de cada workspace).
    static func cargoBuildDirectories(cargoHome: String) -> [String] {
        func isHash(_ path: String, length: Int) -> Bool {
            let name = (path as NSString).lastPathComponent
            return name.count == length && name.allSatisfy(\.isHexDigit)
        }
        return subdirectories(of: (cargoHome as NSString).appendingPathComponent("build"))
            .filter { isHash($0, length: 2) }
            .flatMap { subdirectories(of: $0) }
            .filter { path in
                isHash(path, length: 14) && isCargoTargetDirectory(path)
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
    /// (`~/.<ferramenta>/worktrees/<nome>/target`, `…/<nome>/crates/x/target`).
    static func hiddenCargoTargets(inHome home: String, hiddenDepth: Int = 5) -> [(path: String, displayName: String)] {
        // `.Trash` guarda o que o próprio app já mandou para a Lixeira; os demais
        // são caches enormes de ferramentas que nunca guardam um `target/`.
        let skipped: Set<String> = [".Trash", ".cargo", ".rustup", ".npm", ".nvm", ".gradle", ".m2", ".pub-cache", ".git"]
        let hiddenFolders = subdirectories(of: home).filter {
            let name = ($0 as NSString).lastPathComponent
            return name.hasPrefix(".") && !skipped.contains(name)
        }
        // Uma pasta oculta por worker (algumas, como ~/.claude, são enormes).
        nonisolated(unsafe) var found = Array(repeating: [String](), count: hiddenFolders.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: hiddenFolders.count) { index in
            let targets = fingerprintedTargets(under: hiddenFolders[index], maxDepth: hiddenDepth)
            lock.withLock { found[index] = targets }
        }
        return found.flatMap { $0 }.map {
            ($0, String($0.dropFirst(home.count + (home.hasSuffix("/") ? 0 : 1))))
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

    /// `path` está numa worktree dentro de `root`: qualquer checkout cujo `.git`
    /// é um arquivo (`git worktree add`), seja qual for a ferramenta que o criou
    /// e o nome da pasta (`.wt-<nome>`, `<repo>-worktrees/<nome>`, `.algo/worktrees/<nome>`).
    static func isInsideWorktreeContainer(_ path: String, under root: String) -> Bool {
        guard ScanResult.containsPath(path, in: root) else { return false }
        var current = root
        for component in path.dropFirst(root.count).split(separator: "/") {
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

    /// Há uma worktree do git até `depth` níveis abaixo de `directory`? Não segue links.
    static func containsGitWorktree(_ directory: String, depth: Int) -> Bool {
        guard depth > 0 else { return false }
        return subdirectories(of: directory).contains { child in
            isGitWorktree(child) || containsGitWorktree(child, depth: depth - 1)
        }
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
        (plan.paths + plan.lockOnlyPaths).contains { isBuildInProgress(targetPath: $0) }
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
        case .recentWorktreeBuild:
            return String(localized: "\(name) (\(size)) — built in the last hour, may still be in use")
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
    /// `~/.cargo/build` (ou o do `CARGO_HOME` dos testes), sem links.
    var cargoBuildRoot: String {
        let cargoHome = cargoEnvironment["CARGO_HOME"] ?? (home as NSString).appendingPathComponent(".cargo")
        return URL(fileURLWithPath: cargoHome).appendingPathComponent("build").resolvingSymlinksInPath().path
    }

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
