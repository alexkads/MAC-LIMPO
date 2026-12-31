import Foundation

/// Simuladores e runtimes antigos, um a um (`requiresItemChoice`): dentro de um
/// simulador há apps, contas e bancos que não voltam, e só a pessoa sabe qual
/// usa. Antes o Limpar Tudo zerava todos os desligados. Simulador ligado não se
/// toca; apagar um runtime não apaga os simuladores dele, que voltam a abrir
/// quando ele for baixado de novo.
final class IOSSimulatorsCleaningService: BaseCleaningService, ItemChoosingService, @unchecked Sendable {
    let category: CleaningCategory = .iosSimulators

    typealias Output = (output: String, error: String, exitCode: Int32)
    private let simctl: @Sendable ([String], TimeInterval) -> Output
    private let devicesRoot: String

    init(devicesRoot: String = "~/Library/Developer/CoreSimulator/Devices",
         simctl: @escaping @Sendable ([String], TimeInterval) -> Output = { arguments, timeout in
             ShellExecutor.shared.run("/usr/bin/xcrun", ["simctl"] + arguments, timeout: timeout)
         }) {
        self.devicesRoot = (devicesRoot as NSString).expandingTildeInPath
        self.simctl = simctl
    }

    /// Runtime de simulador instalado como disk image (simctl). Os runtimes
    /// vivem em /Library/Developer/CoreSimulator (Volumes/Cryptex) e um antigo
    /// pode ocupar 15+ GB.
    struct SimulatorRuntime {
        let identifier: String
        let platform: String
        let version: String
        let sizeBytes: Int64
        let deletable: Bool
        /// "iOS 26.5", do identificador: o mesmo nome que os simuladores usam. A
        /// versão pode ter mais partes ("26.5.1").
        let name: String
    }

    /// Um dispositivo de simulador, como `simctl list devices -j` o descreve.
    struct SimulatorDevice: Equatable {
        let udid: String
        let name: String
        /// "iOS 26.5", derivado da chave do runtime.
        let runtime: String
        let state: String
        let isAvailable: Bool
        /// Tamanho da pasta de dados (o que um `erase` zera), informado pelo próprio simctl.
        let dataSize: Int64
        /// Última vez que ligou, se o simctl souber.
        var lastBooted: Date?

        var isShutdown: Bool { state == "Shutdown" }
        var label: String { "\(name) (\(runtime))" }
    }

    /// O que dá para fazer com cada dispositivo.
    struct DevicePlan: Equatable {
        /// Runtime ausente: `simctl delete unavailable` remove o dispositivo inteiro.
        var delete: [SimulatorDevice] = []
        /// Desligados: `simctl erase` zera dados e apps instalados.
        var erase: [SimulatorDevice] = []
        /// Ligados (ou em transição): o `erase` recusa, e apagar mexeria num
        /// simulador em uso. Aparecem na lista, fora do total.
        var inUse: [SimulatorDevice] = []
    }

    /// Runtime baixado pelo MobileAsset que o CoreSimulator não conhece mais
    /// (sobra de um `simctl runtime delete`, que só desregistra). Fica em
    /// /System/Library/AssetsV2, protegido pelo SIP: nem `sudo rm` apaga —
    /// só o `mobileassetd` ou o Terminal da Recuperação.
    struct OrphanRuntimeAsset: Equatable {
        let path: String
        let size: Int64
        /// "iOS 18.3.1 (22D8075)", do Info.plist do asset.
        let label: String
    }

    static let mobileAssetRoot = "/System/Library/AssetsV2"

    private static let runtimePrefix = "runtime:"

    /// O id de uma escolha: a pasta de dados do simulador.
    private func id(of device: SimulatorDevice) -> String {
        "\(devicesRoot)/\(device.udid)/data"
    }

    func scan(progress: (@Sendable (String) -> Void)?) async -> ScanResult {
        progress?(String(localized: "Scanning \(category.displayName)…"))
        let plan = await devicePlan()
        let runtimes = await runBlocking { self.obsoleteRuntimes() }
        let orphans = await runBlocking { self.orphanRuntimeAssets() }

        var choices = plan.erase.map { choice($0, detail: detail(of: $0)) }
        choices += plan.delete.map {
            choice($0, detail: String(localized: "\($0.runtime) isn't installed · deletes the simulator"))
        }
        choices += plan.inUse.map {
            choice($0, detail: detail(of: $0), blocked: String(localized: "Running now: shut it down first"))
        }
        let devices = plan.erase + plan.inUse
        choices += runtimes.map { runtime in
            let name = runtime.name
            let count = devices.filter { $0.runtime == name }.count
            return CleaningChoice(
                id: Self.runtimePrefix + runtime.identifier,
                name: String(localized: "\(name) runtime"),
                detail: count == 0
                    ? String(localized: "Old version · no simulator with data uses it")
                    : String(localized: "Old version · \(count) simulators only open after you download it again"),
                size: runtime.sizeBytes, blockedReason: nil
            )
        }
        choices.sort { $0.size > $1.size }

        let free = choices.filter { $0.blockedReason == nil }
        let blocked = choices.filter { $0.blockedReason != nil }
        var result = ScanResult(
            category: category,
            estimatedSize: free.reduce(0) { $0 + $1.size },
            itemCount: free.count,
            items: free.map { "\($0.name) · \($0.detail) (\(fileHelper.formatBytes($0.size)))" }
        )
        result.choices = choices
        result.keptSize = (blocked.map(\.size) + orphans.map(\.size)).reduce(0, +)
        result.keptItems = blocked.map { "\($0.name) (\(fileHelper.formatBytes($0.size))) — \($0.blockedReason ?? "")" }
            + orphans.map(orphanNote)
        return result
    }

    private func choice(_ device: SimulatorDevice, detail: String, blocked: String? = nil) -> CleaningChoice {
        CleaningChoice(id: id(of: device), name: device.name, detail: detail, size: device.dataSize, blockedReason: blocked)
    }

    /// "iOS 26.5 · apps: 3 · used yesterday": o que ajuda a decidir.
    private func detail(of device: SimulatorDevice) -> String {
        let data = id(of: device)
        var parts = [device.runtime]
        let apps = fileHelper.contentsOfDirectory(atPath: data + "/Containers/Bundle/Application")
            .filter { !$0.hasPrefix(".") }.count
        if apps > 0 { parts.append(String(localized: "apps: \(apps)")) }
        if let date = device.lastBooted {
            parts.append(String(localized: "used \(date.formatted(.relative(presentation: .named)))"))
        }
        return parts.joined(separator: " · ")
    }

    /// O app não consegue apagar um runtime órfão (SIP): diz como fazer.
    private func orphanNote(_ orphan: OrphanRuntimeAsset) -> String {
        // Na Recuperação o volume de dados monta com o próprio nome — "Macintosh
        // HD - Data" na instalação padrão, mas pode ser outro ("Data").
        let volume = (try? URL(fileURLWithPath: "/System/Volumes/Data").resourceValues(forKeys: [.volumeNameKey]))?
            .volumeName ?? "Macintosh HD - Data"
        let command = "rm -rf \"/Volumes/\(volume)\(orphan.path)\""
        return String(
            localized: "Leftover \(orphan.label) (\(fileHelper.formatBytes(orphan.size))) — macOS protects it; in Recovery › Terminal: \(command)"
        )
    }

    /// Sem escolha não sai nada.
    func clean() async -> CleaningResult {
        CleaningResult(category: category, errors: [String(localized: "Choose which simulators to clean.")], success: false)
    }

    func clean(only ids: Set<String>) async -> CleaningResult {
        guard !ids.isEmpty else { return await clean() }
        let startTime = Date()
        var bytesRemoved: Int64 = 0
        var filesRemoved = 0
        var errors: [String] = []

        // Refeito na hora: um simulador pode ter sido ligado depois do scan.
        let plan = await devicePlan()
        let erased = plan.erase.filter { ids.contains(id(of: $0)) }
        let deleted = plan.delete.filter { ids.contains(id(of: $0)) }
        for device in plan.inUse where ids.contains(id(of: device)) {
            errors.append(String(localized: "\(device.label) is running: shut it down first."))
        }
        for (command, devices) in [("erase", erased), ("delete", deleted)] {
            for device in devices {
                let result = await runBlocking { self.simctl([command, device.udid], 120) }
                if result.exitCode != 0 {
                    errors.append(String(localized: "Failed to clean \(device.label): \(result.error)"))
                }
            }
        }

        // Liberado de verdade: tamanho antes menos o que sobrou, pelo próprio simctl.
        // Um dispositivo apagado some da lista e conta inteiro.
        if !(erased + deleted).isEmpty {
            let after = await runBlocking { self.listDevices() }
            let remaining = Dictionary(after.map { ($0.udid, $0.dataSize) }, uniquingKeysWith: { first, _ in first })
            for device in erased + deleted {
                let freed = max(0, device.dataSize - (remaining[device.udid] ?? 0))
                bytesRemoved += freed
                if freed > 0 { filesRemoved += 1 }
            }
        }

        // O simctl fala com o simdiskimaged: não precisa de sudo para um admin.
        for runtime in await runBlocking({ self.obsoleteRuntimes() })
            where ids.contains(Self.runtimePrefix + runtime.identifier) {
            let result = await runBlocking { self.simctl(["runtime", "delete", runtime.identifier], 120) }
            if result.exitCode == 0 {
                bytesRemoved += runtime.sizeBytes
                filesRemoved += 1
            } else {
                errors.append(String(localized: "Failed to delete runtime \(runtime.platform) \(runtime.version)"))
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

    // MARK: - Dispositivos

    private func devicePlan() async -> DevicePlan {
        await runBlocking { Self.plan(for: self.listDevices()) }
    }

    private func listDevices() -> [SimulatorDevice] {
        let result = simctl(["list", "devices", "-j"], 30)
        guard result.exitCode == 0 else { return [] }
        return Self.devices(fromJSON: result.output)
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-26-5" → "iOS 26.5"
    static func runtimeName(_ identifier: String) -> String {
        let tail = identifier.components(separatedBy: ".").last ?? identifier
        let parts = tail.components(separatedBy: "-")
        // "iOS-27-2-iPhone19-4" é a imagem separada do iPhone Duo: também iOS 27.2.
        let version = parts.dropFirst().prefix { Int($0) != nil }
        return version.isEmpty ? tail : "\(parts[0]) \(version.joined(separator: "."))"
    }

    /// Interpreta `simctl list devices -j` (`{"devices": {runtimeId: [device]}}`).
    static func devices(fromJSON json: String) -> [SimulatorDevice] {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let byRuntime = root["devices"] as? [String: [[String: Any]]]
        else { return [] }

        var devices: [SimulatorDevice] = []
        for (runtimeId, entries) in byRuntime {
            let runtime = runtimeName(runtimeId)
            for entry in entries {
                guard let udid = entry["udid"] as? String else { continue }
                devices.append(SimulatorDevice(
                    udid: udid,
                    name: entry["name"] as? String ?? udid,
                    runtime: runtime,
                    state: entry["state"] as? String ?? "Unknown",
                    isAvailable: entry["isAvailable"] as? Bool ?? true,
                    dataSize: (entry["dataPathSize"] as? NSNumber)?.int64Value ?? 0,
                    lastBooted: (entry["lastBootedAt"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
                ))
            }
        }
        return devices.sorted { $0.dataSize > $1.dataSize }
    }

    /// Decide o destino de cada dispositivo. Função pura (testável).
    static func plan(for devices: [SimulatorDevice]) -> DevicePlan {
        var plan = DevicePlan()
        for device in devices {
            if !device.isAvailable {
                plan.delete.append(device)
            } else if device.isShutdown {
                // Recém-criado ou já zerado: nada a ganhar com erase.
                guard device.dataSize > 0 else { continue }
                plan.erase.append(device)
            } else {
                plan.inUse.append(device)
            }
        }
        return plan
    }

    // MARK: - Runtimes

    /// `.asset` de runtime de simulador em AssetsV2 que nenhum runtime do
    /// `simctl runtime list` usa. Sem resposta do simctl, não aponta nada.
    private func orphanRuntimeAssets() -> [OrphanRuntimeAsset] {
        let result = simctl(["runtime", "list", "-j"], 30)
        guard result.exitCode == 0, let registered = Self.registeredImagePaths(fromJSON: result.output) else { return [] }

        let manager = FileManager.default
        let collections = ((try? manager.contentsOfDirectory(atPath: Self.mobileAssetRoot)) ?? [])
            .filter { $0.hasSuffix("SimulatorRuntime") }
        var assets: [String] = []
        for collection in collections {
            let folder = (Self.mobileAssetRoot as NSString).appendingPathComponent(collection)
            for entry in (try? manager.contentsOfDirectory(atPath: folder)) ?? [] where entry.hasSuffix(".asset") {
                assets.append((folder as NSString).appendingPathComponent(entry))
            }
        }

        return Self.orphanAssetPaths(assets, registeredImagePaths: registered).map { path in
            let info = NSDictionary(contentsOfFile: (path as NSString).appendingPathComponent("Info.plist"))
            let properties = info?["MobileAssetProperties"] as? [String: Any]
            let platform = (info?["CFBundleIdentifier"] as? String)?
                .replacingOccurrences(of: "com.apple.MobileAsset.", with: "")
                .replacingOccurrences(of: "SimulatorRuntime", with: "") ?? "Simulator"
            let version = properties?["SimulatorVersion"] as? String ?? "?"
            let build = properties?["Build"] as? String ?? "?"
            return OrphanRuntimeAsset(path: path, size: fileHelper.sizeOfDirectory(atPath: path),
                                      label: "\(platform) \(version) (\(build))")
        }
    }

    /// Caminhos de imagem dos runtimes registrados (`path` de cada entrada de
    /// `simctl runtime list -j`). `nil` se o JSON não for o esperado.
    static func registeredImagePaths(fromJSON json: String) -> [String]? {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
        else { return nil }
        return dict.values.compactMap { $0["path"] as? String }
    }

    /// Assets que não contêm a imagem de nenhum runtime registrado. Função pura.
    static func orphanAssetPaths(_ assets: [String], registeredImagePaths: [String]) -> [String] {
        let registered = registeredImagePaths.map { ($0 as NSString).standardizingPath }
        return assets.filter { asset in
            let prefix = (asset as NSString).standardizingPath + "/"
            return !registered.contains { $0 == String(prefix.dropLast()) || $0.hasPrefix(prefix) }
        }.sorted()
    }

    private func obsoleteRuntimes() -> [SimulatorRuntime] {
        let result = simctl(["runtime", "list", "-j"], 30)
        guard result.exitCode == 0 else { return [] }
        return Self.obsoleteRuntimes(fromJSON: result.output)
    }

    /// Interpreta o JSON de `simctl runtime list -j` (dicionário UDID → info) e
    /// devolve os runtimes deletáveis que não são o mais novo da sua plataforma.
    static func obsoleteRuntimes(fromJSON json: String) -> [SimulatorRuntime] {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
        else { return [] }

        var runtimes: [SimulatorRuntime] = []
        for (identifier, info) in dict {
            guard let version = info["version"] as? String else { continue }
            // "com.apple.CoreSimulator.SimRuntime.iOS-18-3" → "iOS"
            let runtimeId = info["runtimeIdentifier"] as? String ?? ""
            let platform = runtimeId.components(separatedBy: ".").last?
                .components(separatedBy: "-").first
                ?? (info["platformIdentifier"] as? String ?? "unknown")
            runtimes.append(SimulatorRuntime(
                identifier: identifier,
                platform: platform,
                version: version,
                sizeBytes: (info["sizeBytes"] as? NSNumber)?.int64Value ?? 0,
                deletable: info["deletable"] as? Bool ?? true,
                name: runtimeId.isEmpty ? "\(platform) \(version)" : runtimeName(runtimeId)
            ))
        }

        /// Mais novo de cada plataforma (comparação numérica por componente)
        func numbers(_ version: String) -> [Int] {
            version.split(separator: ".").map { Int($0) ?? 0 }
        }
        var newest: [String: [Int]] = [:]
        for runtime in runtimes {
            let version = numbers(runtime.version)
            if let current = newest[runtime.platform], version.lexicographicallyPrecedes(current) { continue }
            newest[runtime.platform] = version
        }

        return runtimes
            .filter(\.deletable)
            // Só versão menor é antiga: a mesma versão pode ter duas imagens (a do
            // iPhone Duo é separada), e as duas estão em dia.
            .filter { numbers($0.version).lexicographicallyPrecedes(newest[$0.platform] ?? []) }
            .sorted { $0.version < $1.version }
    }
}
