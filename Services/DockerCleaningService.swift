import Foundation

class DockerCleaningService: BaseCleaningService, CleaningService, @unchecked Sendable {
    let category: CleaningCategory = .docker

    /// `docker system df -v` mede o tamanho de cada volume percorrendo o disco da
    /// VM; num setup grande passa fácil dos 60s padrão.
    private static let inspectionTimeout: TimeInterval = 180

    /// O CLI do `docker` pode estar instalado mas o daemon desligado (Docker Desktop
    /// fechado). Nesse caso os comandos de prune falham com "Cannot connect to the
    /// Docker daemon" — checamos a conectividade antes para tratar como no-op.
    private func isDaemonRunning() -> Bool {
        shell.execute("docker info", timeout: 15).exitCode == 0
    }

    /// O endereço que o `docker` usa: `DOCKER_HOST` ou o do contexto atual.
    private func endpoint() -> String? {
        if let host = ToolPaths.shared.value("DOCKER_HOST") { return host }
        let result = shell.execute("docker context inspect --format '{{.Endpoints.docker.Host}}'", timeout: 15)
        guard result.exitCode == 0 else { return nil }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Só um socket deste Mac. Com o contexto apontado para um servidor
    /// (`ssh://`, `tcp://`), os prunes apagariam contêineres e volumes de lá.
    static func isLocal(endpoint: String?) -> Bool {
        endpoint?.hasPrefix("unix://") == true
    }

    // MARK: - Parsing

    /// Converte um tamanho do `docker system df` em bytes. Aceita as unidades
    /// decimais que o Docker usa (`B`, `kB`, `MB`, `GB`, `TB`) e descarta o sufixo
    /// de percentual que acompanha o campo `Reclaimable` ("3.913GB (56%)").
    ///
    /// Função pura — o parser anterior removia só o literal "GB" e devolvia `nil`
    /// para "3.913GB (56%)", que é exatamente o formato real do `Reclaimable`.
    /// O resultado era o card do Docker reportar 0 e a limpeza subnotificar tudo.
    static func parseDockerSize(_ raw: String) -> Int64 {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if let parenthesis = text.firstIndex(of: "(") {
            text = String(text[..<parenthesis]).trimmingCharacters(in: .whitespaces)
        }

        // Ordem importa: "B" é sufixo de todas as outras, então vem por último.
        let units: [(suffix: String, multiplier: Double)] = [
            ("TB", 1_000_000_000_000),
            ("GB", 1_000_000_000),
            ("MB", 1_000_000),
            ("KB", 1000),
            ("B", 1)
        ]

        let normalized = text.uppercased()
        for unit in units where normalized.hasSuffix(unit.suffix) {
            let number = normalized.dropLast(unit.suffix.count).trimmingCharacters(in: .whitespaces)
            guard let value = Double(number) else { return 0 }
            return Int64(value * unit.multiplier)
        }

        return 0
    }

    /// Quantas imagens e quantos bytes há na saída de `docker images --format
    /// '{{.Size}}'` (um tamanho por linha). Camadas divididas entre imagens
    /// contam mais de uma vez: é uma estimativa, nunca acima do que o Docker lista.
    static func danglingImages(fromSizes output: String) -> (count: Int, bytes: Int64) {
        let sizes = output.split(whereSeparator: \.isNewline).map { parseDockerSize(String($0)) }.filter { $0 > 0 }
        return (sizes.count, sizes.reduce(0, +))
    }

    // MARK: - Inventário

    /// Um volume local com o necessário para decidir se é lixo ou dado do usuário.
    private struct VolumeInfo {
        let name: String
        let size: Int64
        let inUse: Bool
        /// Volumes anônimos recebem o label `com.docker.volume.anonymous` do próprio
        /// Docker. É a marca autoritativa: adivinhar pelo nome (64 hex) erraria em
        /// volumes nomeados com hash e em anônimos de versões antigas.
        let isAnonymous: Bool

        /// Cache de build com nome conhecido (ver `isRegenerableVolumeName`).
        var isRegenerable: Bool { DockerCleaningService.isRegenerableVolumeName(name) }

        /// Só entra na limpeza o que não está montado e é órfão ou cache de build.
        var isRemovable: Bool { !inUse && (isAnonymous || isRegenerable) }
    }

    /// Sufixos de nome que indicam cache de build — tudo reconstruível pela própria
    /// ferramenta (`cargo build`, `npm install`, `next build`...). Casados contra o
    /// FINAL do nome normalizado (`_` → `-`), porque o compose nomeia volumes como
    /// `<projeto>_<chave>`: "recordarfotos-dev_cargo-target" termina em "-target".
    /// Nada genérico como "cache" ou "data": "redis-cache", "pgdata" e "uploads"
    /// guardam estado de aplicação e continuam preservados.
    static let regenerableVolumeSuffixes: [String] = [
        "target", "cargo", "cargo-registry", "cargo-git", "sccache",
        "node-modules", "next-cache", "nuxt-cache", "turbo-cache", "vite-cache",
        "npm-cache", "yarn-cache", "pnpm-store", "bun-cache",
        "gradle-cache", "maven-cache", "m2-cache", "nuget-cache", "nuget-packages",
        "go-mod-cache", "go-build-cache", "pip-cache", "build-cache"
    ]

    static func isRegenerableVolumeName(_ name: String) -> Bool {
        let normalized = name.lowercased().replacingOccurrences(of: "_", with: "-")
        return regenerableVolumeSuffixes.contains { suffix in
            normalized == suffix || normalized.hasSuffix("-" + suffix)
        }
    }

    /// Lista os volumes locais com tamanho e uso. Uma chamada só — `docker system
    /// df -v` já traz tudo, enquanto `docker volume ls` devolve `Size: N/A`.
    private func localVolumes() -> [VolumeInfo] {
        let result = shell.execute(
            "docker system df -v --format '{{json .Volumes}}'",
            timeout: Self.inspectionTimeout
        )
        guard result.exitCode == 0,
              let data = result.output.data(using: .utf8),
              let entries = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else { return [] }

        return entries.map { entry in
            let labels = entry["Labels"] as? String ?? ""
            let links = Int(entry["Links"] as? String ?? "0") ?? 0
            return VolumeInfo(
                name: entry["Name"] as? String ?? "",
                size: Self.parseDockerSize(entry["Size"] as? String ?? ""),
                inUse: links > 0,
                isAnonymous: labels.contains("com.docker.volume.anonymous")
            )
        }
    }

    /// Espaço recuperável por tipo ("Images", "Containers", "Local Volumes",
    /// "Build Cache"), em bytes.
    private func reclaimableByType() -> [String: Int64] {
        systemDF(field: "Reclaimable")
    }

    /// Uma coluna do `docker system df` (`Size` ou `Reclaimable`) por tipo, em bytes.
    private func systemDF(field: String) -> [String: Int64] {
        let result = shell.execute("docker system df --format '{{.Type}}|{{.\(field)}}'", timeout: 60)
        guard result.exitCode == 0 else { return [:] }

        var totals: [String: Int64] = [:]
        for line in result.output.components(separatedBy: "\n") {
            let parts = line.components(separatedBy: "|")
            guard parts.count == 2 else { continue }
            totals[parts[0].trimmingCharacters(in: .whitespaces)] = Self.parseDockerSize(parts[1])
        }
        return totals
    }

    /// Soma o tamanho de todos os tipos. Usado para medir o antes/depois da
    /// limpeza — o código antigo lia só `head -1`, ou seja, apenas as imagens,
    /// e creditava zero ao que o prune de cache e volumes liberava.
    private func totalDockerSize() -> Int64 {
        let result = shell.execute("docker system df --format '{{.Size}}'", timeout: 60)
        guard result.exitCode == 0 else { return 0 }
        return result.output
            .components(separatedBy: "\n")
            .reduce(Int64(0)) { $0 + Self.parseDockerSize($1) }
    }

    /// Linhas não vazias da saída de um comando (ids, nomes).
    private func lines(_ command: String, timeout: TimeInterval = 30) -> [String] {
        let result = shell.execute(command, timeout: timeout)
        guard result.exitCode == 0 else { return [] }
        return result.output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Contêineres (ligados ou não) que montam o volume.
    private func containers(using volume: String) -> [String] {
        lines("docker ps -a --filter volume=\(volume) --format '{{.Names}}'")
    }

    /// Redes sem nenhum container anexado, fora as três embutidas (bridge/host/none),
    /// que o Docker nunca remove.
    private func unusedNetworkCount() -> Int {
        let result = shell.execute("docker network ls --filter dangling=true -q | wc -l", timeout: 30)
        return Int(result.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    // MARK: - Atualização em staging

    /// O Docker Desktop baixa a próxima versão para
    /// `~/Library/Application Support/com.docker.install/in_progress/Docker.app`
    /// e aplica no próximo restart. Enquanto a cópia ali for MAIS NOVA que a
    /// instalada, é uma atualização pendente e não pode ser tocada. Só quando a
    /// versão em staging já foi instalada (ou é mais antiga) a cópia virou lixo.
    private let stagedInstallerPath = "~/Library/Application Support/com.docker.install/in_progress"
    private let installedAppPath = "/Applications/Docker.app"

    /// `true` quando a cópia em staging não traz nada além do que já está
    /// instalado. Sem versão legível de qualquer um dos lados, preserva.
    static func isStagedInstallerStale(stagedVersion: String?, installedVersion: String?) -> Bool {
        guard let staged = stagedVersion, let installed = installedVersion else { return false }
        func numbers(_ version: String) -> [Int] {
            version.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let stagedNumbers = numbers(staged)
        let installedNumbers = numbers(installed)
        guard !stagedNumbers.isEmpty, !installedNumbers.isEmpty else { return false }
        return !installedNumbers.lexicographicallyPrecedes(stagedNumbers)
    }

    private func bundleShortVersion(at appPath: String) -> String? {
        let plist = (appPath as NSString).appendingPathComponent("Contents/Info.plist")
        guard let data = FileManager.default.contents(atPath: plist),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return dict["CFBundleShortVersionString"] as? String
    }

    /// Path e tamanho da pasta de staging, se ela existir e já estiver obsoleta.
    private func staleStagedInstaller() async -> (path: String, size: Int64)? {
        let stagingDir = fileHelper.expandPath(stagedInstallerPath)
        let stagedApp = (stagingDir as NSString).appendingPathComponent("Docker.app")
        guard fileHelper.fileExists(atPath: stagedApp) else { return nil }
        guard Self.isStagedInstallerStale(
            stagedVersion: bundleShortVersion(at: stagedApp),
            installedVersion: bundleShortVersion(at: installedAppPath)
        ) else {
            logger.log("Docker: atualização pendente em staging; preservada", level: .debug)
            return nil
        }
        return (stagingDir, await fileHelper.sizeOfDirectoryAsync(atPath: stagingDir))
    }

    /// Move a pasta de staging obsoleta para a Lixeira (remoção direta como fallback).
    private func cleanStaleStagedInstaller(errors: inout [String]) async -> (bytes: Int64, removed: Int) {
        guard let staged = await staleStagedInstaller() else { return (0, 0) }
        if fileHelper.trashItem(atPath: staged.path) {
            return (staged.size, 1)
        }
        do {
            try fileHelper.removeItem(atPath: staged.path)
            return (staged.size, 1)
        } catch {
            errors.append(String(localized: "Failed to remove stale Docker staged update"))
            return (0, 0)
        }
    }

    /// Resultado de uma limpeza que parou antes de falar com o daemon (Docker
    /// ausente ou desligado): só o que foi feito fora da VM conta.
    private func offlineResult(
        startTime: Date, bytesRemoved: Int64, filesRemoved: Int, errors: [String]
    ) -> CleaningResult {
        CleaningResult(
            category: category, bytesRemoved: bytesRemoved, filesRemoved: filesRemoved, errors: errors,
            executionTime: Date().timeIntervalSince(startTime), success: errors.isEmpty
        )
    }

    private func scoutCacheSize() async -> Int64 {
        let path = fileHelper.expandPath("~/.docker/scout")
        guard fileHelper.fileExists(atPath: path) else { return 0 }
        return await fileHelper.sizeOfDirectoryAsync(atPath: path)
    }

    // MARK: - Scan

    private func offlineScan(_ items: [String], size: Int64) -> ScanResult {
        ScanResult(category: category, estimatedSize: size, itemCount: items.count, items: items)
    }

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        var items: [String] = []
        var estimatedSize: Int64 = 0

        // Fora da VM, não depende do daemon: instalador em staging já superado.
        if let staged = await staleStagedInstaller(), staged.size > 0 {
            items.append("Stale staged update: \(fileHelper.formatBytes(staged.size))")
            estimatedSize += staged.size
        }

        guard shell.checkCommandExists("docker") else {
            return offlineScan(items + ["Docker not installed"], size: estimatedSize)
        }
        guard Self.isLocal(endpoint: endpoint()) else {
            return offlineScan(
                items + [String(localized: "Docker is set to another machine: nothing is measured or cleaned there")],
                size: estimatedSize
            )
        }
        guard isDaemonRunning() else {
            return offlineScan(items + ["Docker not running"], size: estimatedSize)
        }

        if CleaningOptions.shared.dockerFullCleanup {
            return await fullCleanupScan(items: items, estimatedSize: estimatedSize, progress: progress)
        }

        progress?(String(localized: "Inspecting Docker…"))

        let reclaimable = reclaimableByType()

        // Contêineres parados ficam: um banco criado sem volume nomeado mora
        // dentro deles (ou num volume anônimo que sairia junto).
        var kept: [String] = []
        let stopped = await shell.executeAsync("docker ps -aq -f status=exited -f status=created -f status=dead | wc -l")
        if let count = Int(stopped.output.trimmingCharacters(in: .whitespacesAndNewlines)), count > 0 {
            kept.append(String(localized: "\(count) stopped containers — may hold data; Docker full cleanup removes them"))
        }

        // Imagens: dangling por padrão, todas as não usadas no modo agressivo.
        let aggressive = CleaningOptions.shared.aggressiveMode
        let imageBytes = reclaimable["Images"] ?? 0
        if aggressive {
            // Com `-a` o ganho é o recuperável inteiro; contar imagens não diz nada.
            if imageBytes > 0 {
                items.append("Unused images: \(fileHelper.formatBytes(imageBytes))")
                estimatedSize += imageBytes
            }
        } else {
            // Só as sem tag saem aqui: somar todas as recuperáveis prometia mais.
            let listing = await shell.executeAsync("docker images -f dangling=true --format '{{.Size}}'")
            let dangling = Self.danglingImages(fromSizes: listing.output)
            if dangling.count > 0 {
                items.append("\(dangling.count) dangling images: \(fileHelper.formatBytes(dangling.bytes))")
                estimatedSize += dangling.bytes
            }
        }

        // Build cache — só reporta quando existe de fato. O código antigo usava
        // `grep -i build`, que casa com a linha "Build Cache 0B" e fazia o item
        // aparecer sempre.
        let buildCache = reclaimable["Build Cache"] ?? 0
        if buildCache > 0 {
            items.append("Build cache: \(fileHelper.formatBytes(buildCache))")
            estimatedSize += buildCache
        }

        progress?(String(localized: "Measuring volumes…"))
        let volumes = localVolumes()
        let unused = volumes.filter { !$0.inUse }

        // Anônimos não usados são sobras órfãs de containers já removidos: ninguém
        // os criou de propósito, então é seguro remover.
        let anonymous = unused.filter(\.isAnonymous)
        let anonymousBytes = anonymous.reduce(Int64(0)) { $0 + $1.size }
        if !anonymous.isEmpty {
            items.append("\(anonymous.count) unused anonymous volumes: \(fileHelper.formatBytes(anonymousBytes))")
            estimatedSize += anonymousBytes
        }

        // Nomeados de cache de build (cargo target, node_modules, .next...) são
        // reconstruíveis e costumam ser os maiores do Docker — um `cargo-target`
        // passa fácil de 50 GB e fica dentro do Docker.raw, invisível ao scan de
        // `target/` do Rust Targets.
        let caches = unused.filter { !$0.isAnonymous && $0.isRegenerable }.sorted { $0.size > $1.size }
        if !caches.isEmpty {
            let cacheBytes = caches.reduce(Int64(0)) { $0 + $1.size }
            items.append("\(caches.count) unused build-cache volumes: \(fileHelper.formatBytes(cacheBytes))")
            for volume in caches {
                items.append("    \(volume.name)  (\(fileHelper.formatBytes(volume.size)))")
            }
            estimatedSize += cacheBytes
        }

        // Caches de build ligados a um contêiner ficam de fora (o contêiner está
        // usando), mas costumam ser o grosso do Docker.raw — mostra quem segura
        // cada um, para a decisão de parar o projeto ou ligar a limpeza total.
        let busyCaches = volumes.filter { $0.inUse && !$0.isAnonymous && $0.isRegenerable }
            .sorted { $0.size > $1.size }
        if !busyCaches.isEmpty {
            let busyBytes = busyCaches.reduce(Int64(0)) { $0 + $1.size }
            items.append("ℹ︎ \(busyCaches.count) build-cache volumes in use (\(fileHelper.formatBytes(busyBytes))) " +
                "— stop their containers, or turn on Docker full cleanup:")
            for volume in busyCaches {
                let owners = containers(using: volume.name)
                let suffix = owners.isEmpty ? "" : " — \(owners.joined(separator: ", "))"
                items.append("    \(volume.name)  (\(fileHelper.formatBytes(volume.size)))\(suffix)")
            }
        }

        // Os demais nomeados NUNCA entram na limpeza automática nem no total
        // estimado: um volume "não usado" é só um volume sem container anexado
        // agora, e um compose parado deixa o banco de dados exatamente nesse
        // estado. Listamos com nome e tamanho para a remoção ser consciente.
        let named = unused.filter { !$0.isAnonymous && !$0.isRegenerable }.sorted { $0.size > $1.size }
        if !named.isEmpty {
            let namedBytes = named.reduce(Int64(0)) { $0 + $1.size }
            items.append("⚠ \(named.count) unused named volumes (\(fileHelper.formatBytes(namedBytes))) " +
                "— kept, may hold data. Remove manually:")
            for volume in named {
                items.append("    docker volume rm \(volume.name)  (\(fileHelper.formatBytes(volume.size)))")
            }
        }

        // Cache do Docker Scout (análise de vulnerabilidades, regenerável).
        let scout = await scoutCacheSize()
        if scout > 0 {
            items.append("Docker Scout cache: \(fileHelper.formatBytes(scout))")
            estimatedSize += scout
        }

        logger.log(
            "Docker: \(fileHelper.formatBytes(estimatedSize)) recuperáveis; " +
                "\(named.count) volume(s) nomeado(s) preservado(s)",
            level: .info
        )

        var result = ScanResult(
            category: category,
            estimatedSize: estimatedSize,
            itemCount: items.count,
            items: items
        )
        result.keptItems = kept
        result.keptSize = kept.isEmpty ? 0 : reclaimable["Containers"] ?? 0
        return result
    }

    /// Limpeza total: tudo o que o Docker guarda entra na estimativa, e os
    /// volumes são listados um a um — é ali que estão os bancos de dados.
    private func fullCleanupScan(
        items: [String], estimatedSize: Int64, progress: (@Sendable (String) -> Void)?
    ) async -> ScanResult {
        var items = items
        var estimatedSize = estimatedSize
        progress?(String(localized: "Measuring everything in Docker…"))

        let sizes = systemDF(field: "Size")
        let running = lines("docker ps -q").count
        let containers = lines("docker ps -aq").count
        let images = Set(lines("docker images -aq")).count
        let volumes = localVolumes().sorted { $0.size > $1.size }

        items.append("⚠ Docker full cleanup is on — everything below is deleted (not moved to the Trash):")
        if containers > 0 {
            let note = running > 0 ? " — \(running) running, will be stopped" : ""
            items.append("\(containers) containers and their logs\(note)")
            estimatedSize += sizes["Containers"] ?? 0
        }
        if images > 0 {
            items.append("\(images) images: \(fileHelper.formatBytes(sizes["Images"] ?? 0))")
            estimatedSize += sizes["Images"] ?? 0
        }
        if !volumes.isEmpty {
            let volumeBytes = volumes.reduce(Int64(0)) { $0 + $1.size }
            items.append("\(volumes.count) volumes, databases included: \(fileHelper.formatBytes(volumeBytes))")
            for volume in volumes {
                items.append("    \(volume.name)  (\(fileHelper.formatBytes(volume.size)))")
            }
            estimatedSize += volumeBytes
        }
        if let buildCache = sizes["Build Cache"], buildCache > 0 {
            items.append("Build cache: \(fileHelper.formatBytes(buildCache))")
            estimatedSize += buildCache
        }
        let networks = unusedNetworkCount()
        if networks > 0 {
            items.append("\(networks) networks")
        }
        let scout = await scoutCacheSize()
        if scout > 0 {
            items.append("Docker Scout cache: \(fileHelper.formatBytes(scout))")
            estimatedSize += scout
        }

        logger.log("Docker (limpeza total): \(fileHelper.formatBytes(estimatedSize)) a remover", level: .info)
        return ScanResult(category: category, estimatedSize: estimatedSize, itemCount: items.count, items: items)
    }

    // MARK: - Clean

    func clean() async -> CleaningResult {
        let startTime = Date()
        var filesRemoved = 0
        var errors: [String] = []

        // 0. Instalador em staging já superado (fora da VM; não depende do daemon).
        let staged = await cleanStaleStagedInstaller(errors: &errors)
        let stagedBytes = staged.bytes
        filesRemoved += staged.removed

        // Docker ausente ou daemon desligado = nada mais a limpar (não é uma falha).
        guard shell.checkCommandExists("docker") else {
            logger.log("Docker não instalado; pulando limpeza.", level: .info)
            return offlineResult(
                startTime: startTime, bytesRemoved: stagedBytes, filesRemoved: filesRemoved, errors: errors
            )
        }
        guard Self.isLocal(endpoint: endpoint()), isDaemonRunning() else {
            logger.log("Docker desligado ou em outra máquina; nada a limpar.", level: .info)
            return offlineResult(
                startTime: startTime, bytesRemoved: stagedBytes, filesRemoved: filesRemoved, errors: errors
            )
        }

        let beforeSize = totalDockerSize()
        let fullCleanup = CleaningOptions.shared.dockerFullCleanup

        // 0b. Limpeza total: para tudo antes, para que os prunes abaixo alcancem
        //     todos os contêineres, imagens e volumes. Ids são hex — seguros no shell.
        if fullCleanup {
            let running = lines("docker ps -q")
            if !running.isEmpty {
                let stop = await shell.executeAsync("docker stop " + running.joined(separator: " "), timeout: 300)
                if stop.exitCode != 0 {
                    errors.append(String(localized: "Failed to stop containers: \(stop.error)"))
                }
            }
        }

        // 1. Contêineres: só na limpeza total. Parado pode guardar um banco.
        if fullCleanup {
            let containers = await shell.executeAsync("docker container prune -f", timeout: 60)
            if containers.exitCode != 0 {
                errors.append(String(localized: "Failed to clean containers: \(containers.error)"))
            } else {
                filesRemoved += containers.output.components(separatedBy: "\n").filter { $0.contains("deleted") }.count
            }
        }

        // 2. Imagens. No modo agressivo, TODAS as não usadas (-a); senão, só as
        //    dangling (sem tag). `-a` recupera muito mais, mas exige repull/rebuild.
        let allImages = fullCleanup || CleaningOptions.shared.aggressiveMode
        let imagePrune = allImages ? "docker image prune -a -f" : "docker image prune -f"
        let images = await shell.executeAsync(imagePrune, timeout: 300)
        if images.exitCode != 0 {
            errors.append(String(localized: "Failed to clean images: \(images.error)"))
        } else {
            filesRemoved += images.output.components(separatedBy: "\n").filter { $0.contains("deleted") }.count
        }

        // 3. Todo o build cache (regenerável, sem risco de perda de dados).
        let buildCache = await shell.executeAsync("docker builder prune -a -f", timeout: 300)
        if buildCache.exitCode != 0 {
            errors.append(String(localized: "Failed to clean build cache: \(buildCache.error)"))
        }

        // 4. Redes: só na limpeza total. Não ocupam espaço, e o compose não
        //    recria a que foi criada à mão (`external: true`).
        if fullCleanup {
            let networks = await shell.executeAsync("docker network prune -f", timeout: 60)
            if networks.exitCode != 0 {
                errors.append(String(localized: "Failed to clean networks: \(networks.error)"))
            } else {
                filesRemoved += networks.output.components(separatedBy: "\n")
                    .filter { !$0.isEmpty && !$0.hasSuffix(":") }.count
            }
        }

        // 5. Volumes. Na limpeza total, todos (`-a` inclui os nomeados; sem ele o
        //    prune só pega anônimos). Fora dela, SÓ os não usados que são anônimos
        //    ou cache de build, um a um — um banco de um compose parado conta como
        //    "não usado" e seria apagado junto por um prune.
        if fullCleanup {
            let prune = await shell.executeAsync("docker volume prune -a -f", timeout: 300)
            if prune.exitCode != 0 {
                errors.append(String(localized: "Failed to remove volumes: \(prune.error)"))
            }
        }
        for volume in localVolumes() where !fullCleanup && volume.isRemovable {
            let removal = await shell.executeAsync("docker volume rm \(volume.name)", timeout: 60)
            if removal.exitCode == 0 {
                filesRemoved += 1
                logger.log("Volume removido: \(volume.name)", level: .info)
            } else {
                errors.append(String(localized: "Failed to remove volume \(volume.name)"))
            }
        }

        let afterSize = totalDockerSize()
        var bytesRemoved = max(0, beforeSize - afterSize) + stagedBytes

        // 6. Cache do Docker Scout (fora da VM; regenerado na próxima análise).
        //    Somado DEPOIS do delta da VM para não ser sobrescrito.
        let scout = await cleanScoutCache(errors: &errors)
        bytesRemoved += scout.bytes
        filesRemoved += scout.removed

        // O Docker Desktop monta o disco da VM com `discard`: o que o prune apaga
        // vira buraco no Docker.raw (arquivo esparso) e volta ao macOS sozinho.
        logger.log("Docker: \(fileHelper.formatBytes(bytesRemoved)) liberados", level: .info)

        return CleaningResult(
            category: category,
            bytesRemoved: bytesRemoved,
            filesRemoved: filesRemoved,
            errors: errors,
            executionTime: Date().timeIntervalSince(startTime),
            success: errors.isEmpty
        )
    }

    /// Remove ~/.docker/scout (Lixeira primeiro; remoção direta como fallback).
    private func cleanScoutCache(errors: inout [String]) async -> (bytes: Int64, removed: Int) {
        let scoutPath = fileHelper.expandPath("~/.docker/scout")
        guard fileHelper.fileExists(atPath: scoutPath) else { return (0, 0) }

        let scoutSize = await fileHelper.sizeOfDirectoryAsync(atPath: scoutPath)
        if fileHelper.trashItem(atPath: scoutPath) {
            return (scoutSize, 1)
        }
        do {
            try fileHelper.removeItem(atPath: scoutPath)
            return (scoutSize, 1)
        } catch {
            errors.append(String(localized: "Failed to clean Docker Scout cache"))
            return (0, 0)
        }
    }
}
