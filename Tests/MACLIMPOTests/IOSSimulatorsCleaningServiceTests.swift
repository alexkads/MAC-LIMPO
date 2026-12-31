import XCTest
@testable import MAC_LIMPO

final class IOSSimulatorsCleaningServiceTests: XCTestCase {
    private typealias Service = IOSSimulatorsCleaningService

    /// Formato de `xcrun simctl list devices -j` (campos irrelevantes omitidos).
    private let json = """
    {
      "devices": {
        "com.apple.CoreSimulator.SimRuntime.iOS-26-5": [
          { "udid": "BOOTED", "name": "iPhone 17 Pro Max", "state": "Booted",
            "isAvailable": true, "dataPathSize": 3991977984 },
          { "udid": "OFF", "name": "iPhone 16", "state": "Shutdown",
            "isAvailable": true, "dataPathSize": 1500000000 },
          { "udid": "FRESH", "name": "iPad Air", "state": "Shutdown",
            "isAvailable": true, "dataPathSize": 0 }
        ],
        "com.apple.CoreSimulator.SimRuntime.iOS-17-0": [
          { "udid": "GONE", "name": "iPhone 15", "state": "Shutdown",
            "isAvailable": false, "dataPathSize": 800000000,
            "availabilityError": "runtime profile not found" }
        ]
      }
    }
    """

    func testParsesDevicesWithRuntimeNameAndSize() {
        let devices = Service.devices(fromJSON: json)
        XCTAssertEqual(devices.count, 4)
        let booted = devices.first { $0.udid == "BOOTED" }
        XCTAssertEqual(booted?.runtime, "iOS 26.5")
        XCTAssertEqual(booted?.dataSize, 3_991_977_984)
        XCTAssertEqual(booted?.state, "Booted")
    }

    /// Regressão: com o único simulador ligado, o card mostrava 4 GB e a limpeza
    /// falhava (`erase all` recusa simulador ligado). Ligado fica fora do total.
    func testBootedDeviceIsNeverErasedNorCounted() {
        let plan = Service.plan(for: Service.devices(fromJSON: json))
        XCTAssertEqual(plan.inUse.map(\.udid), ["BOOTED"])
        XCTAssertFalse(plan.erase.contains { $0.udid == "BOOTED" })
    }

    func testPlanSplitsUnavailableShutdownAndSkipsEmpty() {
        let plan = Service.plan(for: Service.devices(fromJSON: json))
        XCTAssertEqual(plan.delete.map(\.udid), ["GONE"])
        XCTAssertEqual(plan.erase.map(\.udid), ["OFF"], "dispositivo sem dados não entra")
    }

    func testOnlyBootedDeviceMeansNothingToClean() {
        let onlyBooted = """
        {"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-5": [
          {"udid": "B", "name": "iPhone", "state": "Booted", "isAvailable": true, "dataPathSize": 4000}
        ]}}
        """
        let plan = Service.plan(for: Service.devices(fromJSON: onlyBooted))
        XCTAssertTrue(plan.erase.isEmpty && plan.delete.isEmpty)
        XCTAssertEqual(plan.inUse.count, 1)
    }

    func testInvalidJSONYieldsNoDevices() {
        XCTAssertTrue(Service.devices(fromJSON: "not json").isEmpty)
        XCTAssertTrue(Service.devices(fromJSON: "{}").isEmpty)
    }

    // MARK: - Escolha um a um

    /// `simctl` de mentira: responde as listas e anota o que mandaram fazer.
    private func service(_ calls: LockedValue<[[String]]>) -> Service {
        let json = json
        let runtimes = """
        {"OLD": {"version": "17.0", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-17-0", "sizeBytes": 7000, "deletable": true},
         "NEW": {"version": "26.5.1", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-26-5", "sizeBytes": 9000, "deletable": true}}
        """
        return Service(devicesRoot: "/tmp/nao-existe") { arguments, _ in
            switch arguments.prefix(2).joined(separator: " ") {
            case "list devices": return (json, "", 0)
            case "runtime list": return (runtimes, "", 0)
            default:
                calls.set(calls.get() + [arguments])
                return ("", "", 0)
            }
        }
    }

    func testOnlyTheChosenSimulatorsAreTouched() async {
        let calls = LockedValue<[[String]]>([])
        let service = service(calls)
        let scan = await service.scan(progress: nil)
        XCTAssertEqual(Set(scan.choices.filter { $0.blockedReason == nil }.map(\.name)), ["iPhone 16", "iPhone 15", "iOS 17.0 runtime"])
        XCTAssertEqual(scan.choices.filter { $0.blockedReason != nil }.map(\.name), ["iPhone 17 Pro Max"])

        _ = await service.clean()
        _ = await service.cleanOffPool(choices: [])
        XCTAssertEqual(calls.get(), [], "Limpar Tudo, Atalhos e MCP não apagam simulador")

        let booted = await service.clean(only: ["/tmp/nao-existe/BOOTED/data"])
        XCTAssertFalse(booted.success)
        XCTAssertEqual(calls.get(), [])

        _ = await service.clean(only: ["/tmp/nao-existe/OFF/data"])
        XCTAssertEqual(calls.get(), [["erase", "OFF"]])
        _ = await service.clean(only: ["/tmp/nao-existe/GONE/data", "runtime:OLD"])
        XCTAssertEqual(calls.get().dropFirst(), [["delete", "GONE"], ["runtime", "delete", "OLD"]])
    }

    /// Duas imagens da mesma versão (a do iPhone Duo é separada): nenhuma é antiga.
    func testTwoImagesOfTheSameVersionAreBothCurrent() {
        let json = """
        {"A": {"version": "27.2", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-2"},
         "B": {"version": "27.2", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4"}}
        """
        XCTAssertTrue(Service.obsoleteRuntimes(fromJSON: json).isEmpty)
    }

    // MARK: - Runtimes órfãos (AssetsV2)

    func testOrphanAssetIsTheOneNoRuntimeUses() {
        let root = "/System/Library/AssetsV2/com_apple_MobileAsset_iOSSimulatorRuntime"
        let used = "\(root)/26c9174130fa5962f3e60f2a49963194dadbae4c.asset"
        let orphan = "\(root)/fb8de9a3438213a1dda310a6ab5eac9ddf8db858.asset"
        let result = IOSSimulatorsCleaningService.orphanAssetPaths(
            [used, orphan], registeredImagePaths: ["\(used)/AssetData"]
        )
        XCTAssertEqual(result, [orphan])
    }

    func testAssetPrefixMustMatchWholeFolderName() {
        // "abc.asset" não pode ser considerado usado por "abc.asset2/AssetData".
        let result = IOSSimulatorsCleaningService.orphanAssetPaths(
            ["/a/abc.asset"], registeredImagePaths: ["/a/abc.asset2/AssetData"]
        )
        XCTAssertEqual(result, ["/a/abc.asset"])
    }

    func testRegisteredImagePathsRejectsUnexpectedJSON() {
        XCTAssertNil(IOSSimulatorsCleaningService.registeredImagePaths(fromJSON: "not json"))
        XCTAssertEqual(
            IOSSimulatorsCleaningService.registeredImagePaths(fromJSON: #"{"X": {"path": "/p/AssetData"}}"#),
            ["/p/AssetData"]
        )
    }
}
