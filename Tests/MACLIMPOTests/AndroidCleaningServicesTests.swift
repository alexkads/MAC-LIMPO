import XCTest
@testable import MAC_LIMPO

/// Android SDK, Android Emulators e Gradle Cache (#42), com pastas de mentira.
final class AndroidCleaningServicesTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!
    private var environment: AndroidEnvironment!

    override func setUpWithError() throws {
        home = fm.temporaryDirectory.appendingPathComponent("android-7-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        environment = AndroidEnvironment(
            sdk: path("sdk"), userHome: path(".android"), avdHomes: [path(".android/avd")], gradleHome: path(".gradle")
        )
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: home)
    }

    // MARK: - Ajudas

    private func path(_ relative: String) -> String { home.path + "/" + relative }
    private func exists(_ relative: String) -> Bool { fm.fileExists(atPath: path(relative)) }

    private func write(_ relative: String, _ text: String? = nil) throws {
        let url = home.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (text.map { Data($0.utf8) } ?? Data(count: 8192)).write(to: url)
    }

    private func emulator(_ arguments: String...) -> RunningProcess {
        RunningProcess(executable: "/sdk/emulator/qemu/darwin-aarch64/qemu-system-aarch64", arguments: ["qemu-system-aarch64"] + arguments)
    }

    private func java(_ arguments: String...) -> RunningProcess {
        RunningProcess(executable: "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java", arguments: ["java"] + arguments)
    }

    private func script(_ text: String) -> RunningProcess {
        RunningProcess(executable: "/bin/zsh", arguments: ["/bin/zsh", "-c", text])
    }

    private func makeImage(_ image: String) throws { try write("sdk/system-images/\(image)/system.img") }

    private func makeEmulator(_ name: String, image: String, label: String? = nil) throws {
        try write(".android/avd/\(name).ini", "path=\(path(".android/avd/\(name).avd"))\ntarget=android-35\n")
        try write(".android/avd/\(name).avd/config.ini",
                  "image.sysdir.1=system-images/\(image)/\n" + (label.map { "avd.ini.displayname=\($0)\n" } ?? ""))
        try write(".android/avd/\(name).avd/userdata-qemu.img.qcow2")
    }

    private func sdkService(roots: [String] = [], processes: [RunningProcess]? = []) -> AndroidSDKCleaningService {
        AndroidSDKCleaningService(environment: environment, projectRoots: roots, processes: { processes })
    }

    /// Manda para uma "Lixeira" dentro da pasta do teste.
    private func emulatorsService(processes: [RunningProcess]? = []) -> AndroidEmulatorsCleaningService {
        let bin = path("Trash")
        return AndroidEmulatorsCleaningService(environment: environment, processes: { processes }, trash: { source in
            let fm = FileManager.default
            try? fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
            return (try? fm.moveItem(atPath: source, toPath: bin + "/" + (source as NSString).lastPathComponent)) != nil
        })
    }

    private func gradleService(_ processes: @escaping @Sendable () -> [RunningProcess]? = { [] }) -> GradleCacheCleaningService {
        GradleCacheCleaningService(environment: environment, processes: processes)
    }

    // MARK: - SDK: imagens de sistema

    func testImageUsedByAnEmulatorIsKeptAndTheUnusedOneGoes() async throws {
        try makeImage("android-35/google_apis/arm64-v8a")
        try makeImage("android-30/default/arm64-v8a")
        try makeEmulator("m2", image: "android-35/google_apis/arm64-v8a", label: "Android rápido")

        let scan = await sdkService().scan(progress: nil)
        XCTAssertEqual(Array(scan.pathSizes.keys), [path("sdk/system-images/android-30/default/arm64-v8a")])
        XCTAssertEqual(scan.keptItems.count, 1)
        XCTAssertTrue(scan.keptItems[0].contains("Android rápido"), scan.keptItems[0])

        let result = await sdkService().clean()
        XCTAssertEqual(result.bytesRemoved, scan.estimatedSize)
        XCTAssertTrue(exists("sdk/system-images/android-35/google_apis/arm64-v8a/system.img"))
        XCTAssertFalse(exists("sdk/system-images/android-30/default/arm64-v8a"))
        XCTAssertTrue(exists(".android/avd/m2.avd/userdata-qemu.img.qcow2"))
    }

    /// Na dúvida sobre o que um emulador usa, nenhuma imagem sai.
    func testNoImageGoesWhenAnEmulatorCannotBeRead() async throws {
        try makeImage("android-30/default/arm64-v8a")
        try write(".android/avd/quebrado.avd/userdata.img")
        let broken = await sdkService().scan(progress: nil)
        XCTAssertEqual(broken.estimatedSize, 0)
        XCTAssertGreaterThan(broken.keptSize, 0)

        try fm.removeItem(atPath: path(".android/avd/quebrado.avd"))
        for processes in [[emulator("-avd", "de_outra_pasta")], nil] {
            let scan = await sdkService(processes: processes).scan(progress: nil)
            XCTAssertEqual(scan.estimatedSize, 0)
        }
        let free = await sdkService().scan(progress: nil)
        XCTAssertGreaterThan(free.estimatedSize, 0)
    }

    func testEmulatorOnADisconnectedDiskStillProtectsImages() async throws {
        try makeImage("android-30/default/arm64-v8a")
        try write(".android/avd/externo.ini", "path=/Volumes/nao-existe-\(UUID())/externo.avd\n")
        let scan = await sdkService().scan(progress: nil)
        XCTAssertEqual(scan.estimatedSize, 0)
        let emulators = await emulatorsService().scan(progress: nil)
        XCTAssertTrue(emulators.choices.isEmpty)
    }

    // MARK: - SDK: NDKs

    func testNdkAskedByAProjectIsKeptWithItsName() async throws {
        for version in ["25.1.8937393", "26.1.10909125", "27.1.12297006", "28.2.13676358"] {
            try write("sdk/ndk/\(version)/source.properties")
        }
        try write("Projects/tuner/.git/HEAD", "x")
        try write("Projects/tuner/android/app/build.gradle.kts", "android { ndkVersion = \"26.1.10909125\" }")
        // React Native: a versão mora no framework.
        try write("Projects/loja/package.json", "{}")
        try write("Projects/loja/node_modules/react-native/gradle/libs.versions.toml", "ndkVersion = \"27.1.12297006\"")

        let service = sdkService(roots: [path("Projects")])
        let scan = await service.scan(progress: nil)
        XCTAssertEqual(Array(scan.pathSizes.keys), [path("sdk/ndk/25.1.8937393")])
        XCTAssertTrue(scan.keptItems.contains { $0.contains("26.1.10909125") && $0.contains("tuner") }, "\(scan.keptItems)")
        XCTAssertTrue(scan.keptItems.contains { $0.contains("27.1.12297006") && $0.contains("loja") }, "\(scan.keptItems)")

        let result = await service.clean()
        XCTAssertEqual(result.bytesRemoved, scan.estimatedSize)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: path("sdk/ndk")).sorted(),
                       ["26.1.10909125", "27.1.12297006", "28.2.13676358"])
    }

    func testNdkAskedThroughFlutterIsKept() throws {
        try write("Projects/app/pubspec.yaml", "name: app")
        try write("Projects/app/android/app/build.gradle", "ndkVersion flutter.ndkVersion")
        try write("Projects/app/android/local.properties", "flutter.sdk=\(path("flutter"))\n")
        try write("flutter/packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt",
                  "val ndkVersion: String = \"26.3.11579264\"")
        let found = AndroidSDKCleaningService.ndkUsers(of: ["26.3.11579264"], roots: [path("Projects")])
        XCTAssertEqual(found.users["26.3.11579264"], ["app"])
        XCTAssertTrue(found.unreadable.isEmpty)
    }

    /// `cargo ndk` não baixa NDK: script, `.cargo/config.toml` e variável do shell contam.
    func testNdkChosenByScriptsCargoOrTheShellIsKept() async throws {
        for version in ["24.0.8215888", "25.1.8937393", "26.1.10909125", "27.1.12297006", "28.2.13676358"] {
            try write("sdk/ndk/\(version)/source.properties")
        }
        try write("Projects/avatar/Cargo.toml", "")
        try write("Projects/avatar/prova/apk.sh", "ANDROID_NDK_HOME=$(ls -d \"$SDK\"/ndk/27.* | head -1)")
        try write("Projects/motor/.cargo/config.toml", "linker = \"/sdk/ndk/26.1.10909125/toolchains/bin/clang\"")
        environment.ndkReferences = ["ANDROID_NDK_HOME": "/sdk/ndk/25.1.8937393"]
        let scan = await sdkService(roots: [path("Projects")]).scan(progress: nil)
        XCTAssertEqual(Array(scan.pathSizes.keys), [path("sdk/ndk/24.0.8215888")], "\(scan.keptItems)")
    }

    func testVersionPrefixMatchesWholeNumbers() {
        let all = ["2.7.1", "27.0.1", "27.1.2"]
        XCTAssertEqual(AndroidSDKCleaningService.versions(all, namedIn: "$SDK/ndk/27.*"), ["27.0.1", "27.1.2"])
        XCTAssertEqual(AndroidSDKCleaningService.versions(all, namedIn: "ndk/27.1*"), ["27.1.2"])
        XCTAssertEqual(AndroidSDKCleaningService.versions(all, namedIn: "ndk/2"), ["2.7.1"])
        XCTAssertEqual(AndroidSDKCleaningService.versions(all, namedIn: "ndk/$VERSAO"), [])
    }

    /// Pasta de projetos que não abre não é pasta sem projetos.
    func testUnreadableProjectFolderKeepsOldNdks() async throws {
        for version in ["26.1.10909125", "28.2.13676358"] { try write("sdk/ndk/\(version)/source.properties") }
        try write("Projects/app/build.gradle", "ndkVersion \"26.1.10909125\"")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: path("Projects"))
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path("Projects")) }
        let service = sdkService(roots: [path("Projects")])
        let scan = await service.scan(progress: nil)
        XCTAssertEqual(scan.estimatedSize, 0)
        XCTAssertEqual(scan.keptItems.count, 1)
        _ = await service.clean()
        XCTAssertTrue(exists("sdk/ndk/26.1.10909125"))
    }

    /// Shell de login sem resposta: pode haver emulador numa pasta que só ele conhece.
    func testNothingGoesWhenTheShellCouldNotBeRead() async throws {
        try makeImage("android-30/default/arm64-v8a")
        for version in ["26.1.10909125", "28.2.13676358"] { try write("sdk/ndk/\(version)/source.properties") }
        environment.shellWasRead = false
        let scan = await sdkService().scan(progress: nil)
        XCTAssertEqual(scan.estimatedSize, 0)
        XCTAssertEqual(scan.keptItems.count, 2)
    }

    // MARK: - Emuladores

    /// O caminho do Clean All, dos Atalhos e do MCP: sem escolha, nada sai.
    func testCleaningWithoutAChoiceRemovesNothing() async throws {
        try makeEmulator("m2", image: "android-35/google_apis/arm64-v8a")
        for service: any CleaningService in [emulatorsService(), sdkService(), gradleService()] {
            _ = await service.clean()
            _ = await service.cleanOffPool(choices: [])
        }
        XCTAssertTrue(exists(".android/avd/m2.avd/userdata-qemu.img.qcow2"))
        XCTAssertTrue(exists(".android/avd/m2.ini"))
    }

    func testChosenEmulatorGoesToTheTrashAndComesBackWhole() async throws {
        try makeEmulator("um", image: "android-35/google_apis/arm64-v8a", label: "Um")
        try makeEmulator("dois", image: "android-35/google_apis/arm64-v8a")
        let service = emulatorsService()
        let scan = await service.scan(progress: nil)
        XCTAssertEqual(Set(scan.choices.map(\.name)), ["Um", "dois"])
        XCTAssertTrue(scan.choices.allSatisfy { $0.detail.contains("Android 15") && $0.size > 0 }, "\(scan.choices)")
        let chosen = Set([path(".android/avd/um.avd")])
        XCTAssertEqual(scan.limited(to: chosen).items, ["Um"])

        let result = await service.cleanOffPool(choices: chosen)
        XCTAssertTrue(result.success, "\(result.errors)")
        XCTAssertEqual(result.bytesRemoved, scan.limited(to: chosen).estimatedSize)
        XCTAssertFalse(exists(".android/avd/um.avd"))
        XCTAssertFalse(exists(".android/avd/um.ini"))
        XCTAssertTrue(exists(".android/avd/dois.avd"))

        for item in ["um.avd", "um.ini"] {
            try fm.moveItem(atPath: path("Trash/\(item)"), toPath: path(".android/avd/\(item)"))
        }
        let restored = await service.scan(progress: nil)
        XCTAssertEqual(restored.choices.map(\.id).sorted(), scan.choices.map(\.id).sorted())
        XCTAssertEqual(restored.estimatedSize, scan.estimatedSize)
    }

    /// Sem Lixeira o emulador fica: nunca é apagado de vez.
    func testEmulatorStaysWhenTheTrashRefusesIt() async throws {
        try makeEmulator("m2", image: "android-35/google_apis/arm64-v8a")
        let service = AndroidEmulatorsCleaningService(environment: environment, processes: { [] }, trash: { _ in false })
        let result = await service.clean(only: [path(".android/avd/m2.avd")])
        XCTAssertFalse(result.success)
        XCTAssertEqual(result.bytesRemoved, 0)
        XCTAssertTrue(exists(".android/avd/m2.avd/config.ini"))
    }

    func testRunningEmulatorCannotBeChosen() async throws {
        try makeEmulator("m2", image: "android-35/google_apis/arm64-v8a")
        let id = path(".android/avd/m2.avd")
        for processes in [[emulator("-avd", "m2", "-port", "5580")], [emulator("@m2")], nil] {
            let service = emulatorsService(processes: processes)
            let scan = await service.scan(progress: nil)
            XCTAssertEqual(scan.estimatedSize, 0)
            XCTAssertNotNil(scan.choices.first?.blockedReason)
            XCTAssertEqual(scan.keptItems.count, 1)
            XCTAssertEqual(scan.limited(to: [id]).estimatedSize, 0)
            let result = await service.clean(only: [id])
            XCTAssertFalse(result.success)
            XCTAssertTrue(exists(".android/avd/m2.avd"))
        }
    }

    /// O `multiinstance.lock` fica no disco com o emulador desligado: só a trava presa conta.
    func testHeldLockBlocksButALeftoverFileDoesNot() async throws {
        try makeEmulator("m2", image: "android-35/google_apis/arm64-v8a")
        try write(".android/avd/m2.avd/multiinstance.lock", "")
        let idle = await emulatorsService().scan(progress: nil)
        XCTAssertNil(idle.choices.first?.blockedReason)

        let descriptor = open(path(".android/avd/m2.avd/multiinstance.lock"), O_RDWR)
        defer { close(descriptor) }
        XCTAssertEqual(flock(descriptor, LOCK_EX), 0)
        let locked = await emulatorsService().scan(progress: nil)
        XCTAssertNotNil(locked.choices.first?.blockedReason)
    }

    // MARK: - Gradle

    private func makeGradle(distributions: Int = 4) throws {
        for file in [".gradle/caches/a.jar", ".gradle/daemon/log", ".gradle/.tmp/x", ".android/build-cache/b", ".android/cache/c",
                     ".gradle/gradle.properties", ".gradle/wrapper/dists/CACHEDIR.TAG"] {
            try write(file)
        }
        for index in 1 ... distributions {
            try write(".gradle/wrapper/dists/gradle-\(index)-bin/x/gradle.jar")
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(index) * 86400)],
                                 ofItemAtPath: path(".gradle/wrapper/dists/gradle-\(index)-bin"))
        }
    }

    func testGradleEstimateMatchesWhatIsFreedAndKeepsTheTwoNewestDistributions() async throws {
        try makeGradle()
        let scan = await gradleService().scan(progress: nil)
        let result = await gradleService().clean()
        XCTAssertTrue(result.success, "\(result.errors)")
        XCTAssertGreaterThan(result.bytesRemoved, 0)
        XCTAssertEqual(result.bytesRemoved, scan.estimatedSize)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: path(".gradle/wrapper/dists")).sorted(),
                       ["CACHEDIR.TAG", "gradle-3-bin", "gradle-4-bin"])
        XCTAssertFalse(exists(".gradle/caches"))
        XCTAssertTrue(exists(".gradle/gradle.properties"))
        let after = await gradleService().scan(progress: nil)
        XCTAssertEqual(after.estimatedSize, 0)
    }

    func testRunningGradleKeepsItsCache() async throws {
        try makeGradle()
        let daemon = java("-Xmx2g", "org.gradle.launcher.daemon.bootstrap.GradleDaemon", "9.1")
        for processes in [[daemon], nil] {
            let service = gradleService { processes }
            let scan = await service.scan(progress: nil)
            XCTAssertEqual(scan.estimatedSize, 0)
            XCTAssertGreaterThan(scan.keptSize, 0)
            XCTAssertTrue(scan.keptItems.allSatisfy { $0.contains("Gradle is running") })
            let result = await service.clean()
            XCTAssertEqual(result.bytesRemoved, 0)
            XCTAssertTrue(exists(".gradle/caches/a.jar"))
        }
    }

    func testOnlyJavaProcessesCountAsGradle() {
        func running(_ process: RunningProcess) -> Bool {
            GradleCacheCleaningService.isGradleRunning(processes: [process], gradleHome: "/Users/a/.gradle")
        }
        XCTAssertTrue(running(java("-cp", "/Users/a/.gradle/caches/kotlin.jar", "org.jetbrains.kotlin.daemon.KotlinCompileDaemon")))
        XCTAssertTrue(running(java("-jar", "gradle/wrapper/gradle-wrapper.jar")))
        XCTAssertFalse(running(java("-jar", "servidor.jar")))
        XCTAssertFalse(running(RunningProcess(executable: "/usr/bin/vim", arguments: ["vim", "/Users/a/.gradle/gradle.properties"])))
        XCTAssertFalse(running(script("/x/bin/java -jar gradle-wrapper.jar org.gradle.")), "um script que cita o Gradle não é o Gradle")
    }

    /// Um agente ou script esperando para abrir o emulador não é o emulador.
    func testAScriptThatMentionsTheEmulatorIsNotTheEmulator() async throws {
        try makeImage("android-30/default/arm64-v8a")
        try makeEmulator("m2", image: "android-35/google_apis/arm64-v8a")
        let waiting = script("until livre; do sleep 45; done; ~/sdk/emulator/emulator -avd m2 ; emulator -avd $NOME")
        let emulators = await emulatorsService(processes: [waiting]).scan(progress: nil)
        XCTAssertNil(emulators.choices.first?.blockedReason)
        let sdk = await sdkService(processes: [waiting]).scan(progress: nil)
        XCTAssertGreaterThan(sdk.estimatedSize, 0)
    }

    /// Lê processos de verdade: argumento com espaço continua um só.
    func testReadsRealProcessArguments() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash") // o /bin/sh troca de executável ao abrir
        process.arguments = ["-c", "sleep 20; true", "-avd", "nome com espaço"]
        try process.run()
        defer { process.terminate() }
        let read = try XCTUnwrap(RunningProcess.read(pid: process.processIdentifier))
        XCTAssertEqual(read.name, "bash")
        XCTAssertEqual(Array(read.arguments.dropFirst()), process.arguments)
        XCTAssertTrue(try XCTUnwrap(RunningProcess.all()).contains(read))
        XCTAssertNil(RunningProcess.parse([1, 0, 0, 0]))
    }

    /// Dev Packages limpava o `~/.gradle/caches` sem olhar se o Gradle rodava.
    func testDevPackagesNoLongerTouchesGradle() async {
        let scan = await DevPackagesCleaningService().scan(progress: nil)
        XCTAssertFalse(scan.items.contains { $0.contains("Gradle") })
        XCTAssertFalse(scan.pathSizes.keys.contains { $0.contains("/.gradle") })
    }
}
