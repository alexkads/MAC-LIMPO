import SwiftUI

enum CleaningCategory: String, CaseIterable, Identifiable, Sendable {
    // Desenvolvimento
    case docker = "Docker"
    case devPackages = "Dev Packages"
    case xcodeCache = "Xcode Cache"
    case iosSimulators = "iOS Simulators"
    case ideCache = "IDE Cache"
    case androidSDK = "Android SDK"
    case androidEmulators = "Android Emulators"
    case gradleCache = "Gradle Cache"
    case playwright = "Playwright"
    case cargo = "Cargo/Rust"
    case homebrew = "Homebrew"
    case terminalLogs = "Terminal Logs"

    // Sistema
    case tempFiles = "Temp Files"
    case logs = "Logs"
    case appCache = "App Cache"
    case downloads = "Old Downloads"
    case trash = "Trash Bin"

    // Navegadores e Apps
    case browserCache = "Browser Cache"
    case spotifyCache = "Spotify Cache"
    case slackCache = "Slack Cache"
    case messagingApps = "Messaging Apps"
    case adobeCache = "Adobe Cache"

    // Email e Mensagens
    case mailAttachments = "Mail Attachments"
    case messagesAttachments = "Messages Attachments"

    // System Deep Clean
    case systemData = "System Data"
    case varFolders = "Var Folders"
    case aiTools = "AI Tools"
    case creativeApps = "Creative Apps"
    case podcasts = "Podcasts"
    case appLeftovers = "App Leftovers"
    case development = "Project Builds"
    case rustTargets = "Rust Targets"
    case cargoBuildCache = "Cargo Build Cache"

    // Novos serviços
    case pnpm = "pnpm Store"
    case goCache = "Go Cache"
    case devApiTools = "API Tools"
    case notionCache = "Notion Cache"
    case cypress = "Cypress"
    case nugetCache = "NuGet Cache"
    case bunCache = "Bun Cache"
    case pubCache = "pub Cache"
    case googleCache = "Google Cache"

    // Dev tooling e IA
    case nvmVersions = "Node Versions"
    case expoCache = "Expo Cache"
    case zedCache = "Zed Cache"
    case aiModels = "AI Models"
    case dotnetSdks = ".NET SDKs"
    case kotlinNative = "Kotlin Native"
    case dartAnalysis = "Dart Analysis"

    /// Jobs da pessoa (e os prontos que ela ativou): `JobsCleaningService`.
    case customJobs = "Your Jobs"

    var group: CleaningGroup {
        switch self {
        case .docker, .xcodeCache, .devPackages, .ideCache, .androidSDK, .androidEmulators, .gradleCache,
             .playwright, .cargo, .homebrew, .terminalLogs, .aiTools, .iosSimulators, .pnpm, .goCache, .devApiTools, .cypress,
             .nugetCache, .bunCache, .pubCache,
             .nvmVersions, .expoCache, .zedCache, .aiModels, .dotnetSdks,
             .kotlinNative, .dartAnalysis:
            .development
        case .systemData, .tempFiles, .logs, .trash, .varFolders, .appLeftovers:
            .system
        case .development, .rustTargets, .cargoBuildCache:
            .development
        case .appCache, .browserCache, .adobeCache, .downloads, .creativeApps, .notionCache, .googleCache:
            .apps
        case .slackCache, .messagingApps, .mailAttachments, .messagesAttachments:
            .communication
        case .spotifyCache, .podcasts:
            .media
        case .customJobs:
            .jobs
        }
    }

    /// Entra no Clean All. A Lixeira fica de fora: as outras categorias mandam
    /// itens para ela, e esvaziá-la na mesma passada apagava de vez o que tinha
    /// acabado de chegar — a confirmação promete que dá para restaurar. Os
    /// emuladores e simuladores também: só saem escolhidos um a um.
    var includedInCleanAll: Bool {
        self != .trash && !requiresItemChoice
    }

    /// A pessoa escolhe item por item, no app: guarda dados que não voltam. Fora
    /// do Clean All, dos totais, dos Atalhos e do MCP, em qualquer modo.
    var requiresItemChoice: Bool {
        self == .androidEmulators || self == .iosSimulators
    }

    /// Como a limpeza remove os arquivos: para o Lixo (dá para restaurar e o
    /// espaço só volta ao esvaziar) ou de vez. Segue o que cada service faz —
    /// os que herdam de `PathBasedCleaningService` mandam para o Lixo
    /// (`CleaningCategoryRemovalTests` confere).
    var removal: RemovalMethod {
        switch self {
        case .docker, .devPackages, .logs, .xcodeCache, .iosSimulators, .trash,
             .spotifyCache, .adobeCache, .androidSDK, .dotnetSdks,
             .messagingApps, .homebrew, .systemData, .varFolders, .rustTargets,
             .cargoBuildCache, .gradleCache:
            .permanent
        case .customJobs:
            // Segue os jobs: se algum apaga de vez ou roda comando, a Revisão avisa.
            JobsCleaningService.removalHint
        default:
            .trash
        }
    }

    /// Nome na interface, traduzido. O rawValue fica como identidade estável
    /// (id do ForEach, logs) e não deve aparecer na tela.
    var displayName: String {
        switch self {
        case .docker: String(localized: "Docker")
        case .devPackages: String(localized: "Dev Packages")
        case .xcodeCache: String(localized: "Xcode Cache")
        case .iosSimulators: String(localized: "iOS Simulators")
        case .ideCache: String(localized: "IDE Cache")
        case .androidSDK: String(localized: "Android SDK")
        case .androidEmulators: String(localized: "Android Emulators")
        case .gradleCache: String(localized: "Gradle Cache")
        case .playwright: String(localized: "Playwright")
        case .cargo: String(localized: "Cargo/Rust")
        case .homebrew: String(localized: "Homebrew")
        case .terminalLogs: String(localized: "Terminal Logs")
        case .tempFiles: String(localized: "Temp Files")
        case .logs: String(localized: "Logs")
        case .appCache: String(localized: "App Cache")
        case .downloads: String(localized: "Old Downloads")
        case .trash: String(localized: "Trash Bin")
        case .browserCache: String(localized: "Browser Cache")
        case .spotifyCache: String(localized: "Spotify Cache")
        case .slackCache: String(localized: "Slack Cache")
        case .messagingApps: String(localized: "Messaging Apps")
        case .adobeCache: String(localized: "Adobe Cache")
        case .mailAttachments: String(localized: "Mail Attachments")
        case .messagesAttachments: String(localized: "Messages Attachments")
        case .systemData: String(localized: "System Data")
        case .varFolders: String(localized: "Var Folders")
        case .aiTools: String(localized: "AI Tools")
        case .creativeApps: String(localized: "Creative Apps")
        case .podcasts: String(localized: "Podcasts")
        case .appLeftovers: String(localized: "App Leftovers")
        case .development: String(localized: "Project Builds")
        case .rustTargets: String(localized: "Rust Targets")
        case .cargoBuildCache: String(localized: "Cargo Build Cache")
        case .pnpm: String(localized: "pnpm Store")
        case .goCache: String(localized: "Go Cache")
        case .devApiTools: String(localized: "API Tools")
        case .notionCache: String(localized: "Notion Cache")
        case .cypress: String(localized: "Cypress")
        case .nugetCache: String(localized: "NuGet Cache")
        case .bunCache: String(localized: "Bun Cache")
        case .pubCache: String(localized: "pub Cache")
        case .googleCache: String(localized: "Google Cache")
        case .nvmVersions: String(localized: "Node Versions")
        case .expoCache: String(localized: "Expo Cache")
        case .zedCache: String(localized: "Zed Cache")
        case .aiModels: String(localized: "AI Models")
        case .dotnetSdks: String(localized: ".NET SDKs")
        case .kotlinNative: String(localized: "Kotlin Native")
        case .dartAnalysis: String(localized: "Dart Analysis")
        case .customJobs: String(localized: "Your Jobs")
        }
    }

    var id: String {
        rawValue
    }

    var icon: String {
        switch self {
        case .docker: "shippingbox.fill"
        case .devPackages: "hammer.fill"
        case .xcodeCache: "chevron.left.forwardslash.chevron.right"
        case .iosSimulators: "iphone.gen3"
        case .ideCache: "laptopcomputer"
        case .androidSDK: "wrench.and.screwdriver.fill"
        case .androidEmulators: "candybarphone"
        case .gradleCache: "shippingbox.and.arrow.backward.fill"
        case .playwright: "theatermasks.fill"
        case .cargo: "shippingbox"
        case .rustTargets: "cube.transparent"
        case .cargoBuildCache: "square.stack.3d.down.right.fill"
        case .homebrew: "mug.fill"
        case .terminalLogs: "terminal.fill"
        case .tempFiles: "doc.fill"
        case .logs: "list.bullet.rectangle.fill"
        case .appCache: "tray.full.fill"
        case .downloads: "arrow.down.circle.fill"
        case .trash: "trash.fill"
        case .browserCache: "network"
        case .spotifyCache: "music.note"
        case .slackCache: "bubble.left.and.bubble.right.fill"
        case .messagingApps: "bubble.left.and.text.bubble.right.fill"
        case .adobeCache: "paintbrush.fill"
        case .mailAttachments: "envelope.fill"
        case .messagesAttachments: "message.fill"
        case .systemData: "internaldrive.fill"
        case .varFolders: "folder.fill"
        case .aiTools: "brain.head.profile"
        case .creativeApps: "paintpalette.fill"
        case .podcasts: "mic.fill"
        case .appLeftovers: "exclamationmark.triangle.fill"
        case .development: "hammer.fill"
        case .pnpm: "shippingbox.and.arrow.backward.fill"
        case .goCache: "hare.fill"
        case .devApiTools: "network.badge.shield.half.filled"
        case .notionCache: "doc.richtext.fill"
        case .cypress: "checkmark.shield.fill"
        case .nugetCache: "cube.box.fill"
        case .bunCache: "takeoutbag.and.cup.and.straw.fill"
        case .pubCache: "bird.fill"
        case .googleCache: "globe"
        case .nvmVersions: "hexagon.fill"
        case .expoCache: "atom"
        case .zedCache: "bolt.fill"
        case .aiModels: "cpu.fill"
        case .dotnetSdks: "square.stack.3d.up.fill"
        case .kotlinNative: "k.square.fill"
        case .dartAnalysis: "text.magnifyingglass"
        case .customJobs: "bolt.fill"
        }
    }

    var color: Color {
        switch self {
        case .docker: Color(hex: "2196F3")
        case .devPackages: Color(hex: "FF6F00")
        case .xcodeCache: Color(hex: "147EFB")
        case .iosSimulators: Color(hex: "5AC8FA")
        case .ideCache: Color(hex: "007ACC")
        case .androidSDK: Color(hex: "3DDC84")
        case .androidEmulators: Color(hex: "2BA866") // Android, tom mais escuro
        case .gradleCache: Color(hex: "1C8A9E") // Gradle, azul-petróleo
        case .playwright: Color(hex: "2EAD33")
        case .cargo: Color(hex: "FF6B35")
        case .rustTargets: Color(hex: "CE422B")
        case .cargoBuildCache: Color(hex: "A72145") // Rust, tom mais escuro
        case .homebrew: Color(hex: "FBB040")
        case .terminalLogs: Color(hex: "00C9A7")
        case .tempFiles: Color(hex: "9C27B0")
        case .logs: Color(hex: "00BCD4")
        case .appCache: Color(hex: "4CAF50")
        case .downloads: Color(hex: "FF9800")
        case .trash: Color(hex: "F44336")
        case .browserCache: Color(hex: "3F51B5")
        case .spotifyCache: Color(hex: "1DB954")
        case .slackCache: Color(hex: "4A154B")
        case .messagingApps: Color(hex: "25D366")
        case .adobeCache: Color(hex: "FF0000")
        case .mailAttachments: Color(hex: "2196F3")
        case .messagesAttachments: Color(hex: "34C759")
        case .systemData: Color(hex: "8E44AD")
        case .varFolders: Color(hex: "E67E22")
        case .aiTools: Color(hex: "9B59B6")
        case .creativeApps: Color(hex: "E91E63")
        case .podcasts: Color(hex: "673AB7")
        case .appLeftovers: Color(hex: "C0392B") // Red for leftovers
        case .development: Color(hex: "E67E22")
        case .pnpm: Color(hex: "F9A825") // pnpm orange/gold
        case .goCache: Color(hex: "00ACD7") // Go cyan
        case .devApiTools: Color(hex: "FF6C37") // Postman orange
        case .notionCache: Color(hex: "37352F") // Notion dark
        case .cypress: Color(hex: "04C38E") // Cypress teal
        case .nugetCache: Color(hex: "004880") // NuGet blue
        case .bunCache: Color(hex: "F472B6") // Bun pink
        case .pubCache: Color(hex: "0175C2") // Dart blue
        case .googleCache: Color(hex: "4285F4") // Google blue
        case .nvmVersions: Color(hex: "339933") // Node green
        case .expoCache: Color(hex: "4630EB") // Expo indigo
        case .zedCache: Color(hex: "084CCF") // Zed blue
        case .aiModels: Color(hex: "5856D6") // System indigo
        case .dotnetSdks: Color(hex: "512BD4") // .NET purple
        case .kotlinNative: Color(hex: "7F52FF") // Kotlin purple
        case .dartAnalysis: Color(hex: "02569B") // Flutter blue
        case .customJobs: Color(hex: "7650D8")
        }
    }

    var gradient: LinearGradient {
        LinearGradient(
            colors: [color, color.opacity(0.7)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var description: String {
        switch self {
        case .docker:
            String(localized: "Remove unused images, build cache and unused cache volumes (stopped containers stay)")
        case .devPackages:
            String(localized: "Clear npm, pip, brew, and cargo caches")
        case .xcodeCache:
            String(localized: "Clean DerivedData, device support, and build caches (keeps Archives)")
        case .iosSimulators:
            String(localized: "Simulators with their apps, accounts and data, and old runtimes: you choose which ones to clean")
        case .ideCache:
            String(localized: "Clean JetBrains, VS Code and Cursor caches, obsolete extensions and local history older than 90 days")
        case .androidSDK:
            String(localized: "Remove system images no emulator uses and old NDKs no project asks for")
        case .androidEmulators:
            String(localized: "Android emulators with their apps, accounts and data: you choose which ones go to the Trash")
        case .gradleCache:
            String(localized: "Gradle and Android build caches and old Gradle versions, downloaded again on the next build")
        case .playwright:
            String(localized: "Remove Playwright browser caches")
        case .cargo:
            String(localized: "Clean Rust/Cargo build cache and registry")
        case .homebrew:
            String(localized: "Clear Homebrew downloads, old versions and dependencies nothing uses")
        case .terminalLogs:
            String(localized: "Remove old terminal log files")
        case .tempFiles:
            String(localized: "Move what sat untouched in /tmp for 7+ days to the Trash")
        case .logs:
            String(localized: "Remove log files untouched for 30+ days")
        case .appCache:
            String(localized: "Clear application caches")
        case .downloads:
            String(localized: "Move downloads untouched for 30+ days to the Trash")
        case .trash:
            String(localized: "Empty the Trash for good (not part of Clean All)")
        case .browserCache:
            String(localized: "Clear Safari, Chrome, Firefox cache")
        case .spotifyCache:
            String(localized: "Clean Spotify offline cache")
        case .slackCache:
            String(localized: "Clear Slack cache and temp files")
        case .messagingApps:
            String(localized: "Clean WhatsApp, Teams, Discord caches")
        case .adobeCache:
            String(localized: "Clear Adobe apps cache and media files")
        case .mailAttachments:
            String(localized: "Copies of attachments opened in Mail, untouched for 30+ days")
        case .messagesAttachments:
            String(localized: "Clear the Messages cache (attachments stay: they are your message history)")
        case .systemData:
            String(localized: "Caches of closed apps and of command-line tools, rebuilt when needed")
        case .varFolders:
            String(localized: "Clean /var/folders temp caches (Chrome, Metal, clang)")
        case .aiTools:
            String(localized: "Clear AI tools cache (Claude, Gemini, Cursor, Copilot)")
        case .creativeApps:
            String(localized: "Clean Canva, Affinity, Figma caches")
        case .podcasts:
            String(localized: "Remove downloaded episodes and caches")
        case .appLeftovers:
            String(localized: "Remove data from uninstalled apps (JetBrains, Trae, etc)")
        case .development:
            String(localized: "Clean Node, Next.js, .NET, Swift, Gradle/Kotlin, and Flutter project build artifacts")
        case .rustTargets:
            String(localized: "Clean Rust project target/ folders with cargo clean")
        case .cargoBuildCache:
            String(localized: "Cargo's shared build cache in ~/.cargo/build, rebuilt on the next build")
        case .pnpm:
            String(localized: "Clean pnpm package store and dlx/metadata caches")
        case .goCache:
            String(localized: "Clean Go module cache, build cache, and gopls")
        case .devApiTools:
            String(localized: "Clean Postman, Insomnia, Bruno caches and logs")
        case .notionCache:
            String(localized: "Remove Notion asset cache and GPU caches")
        case .cypress:
            String(localized: "Clean Cypress test data and browser binary cache")
        case .nugetCache:
            String(localized: "Clear the global NuGet package cache (restored on dotnet build)")
        case .bunCache:
            String(localized: "Clear Bun's global install cache")
        case .pubCache:
            String(localized: "Clear downloaded Dart/Flutter pub packages (re-fetched on pub get)")
        case .googleCache:
            String(localized: "Clear Chrome regenerable profile caches (AI models need aggressive mode)")
        case .nvmVersions:
            String(localized: "Remove old Node versions from nvm, fnm, volta, asdf, mise and n (keeps the default and the newest per major)")
        case .expoCache:
            String(localized: "Clear Expo Go, APK, and simulator app caches")
        case .zedCache:
            String(localized: "Remove Zed's downloaded runtimes, language servers, and logs")
        case .aiModels:
            String(localized: "Remove local AI model caches (Ollama/LM Studio models need aggressive mode)")
        case .dotnetSdks:
            String(localized: "Remove superseded .NET SDK and runtime patches (keeps newest of each line; asks admin password)")
        case .kotlinNative:
            String(localized: "Kotlin/Native toolchains and dependencies untouched for 30+ days, and old Kotlin daemon logs (re-downloaded by Gradle)")
        case .dartAnalysis:
            String(localized: "Dart analysis server cache used by Flutter and Dart editors (rebuilt when a project opens)")
        case .customJobs:
            String(localized: "Cleanups you set up for this Mac, or that an agent proposed and you approved")
        }
    }
}

extension CleaningCategory {
    /// O que se perde nas categorias de escolha, dito na Revisão e na confirmação.
    var choiceWarning: String? {
        switch self {
        case .androidEmulators: Self.androidEmulatorsWarning
        case .iosSimulators: String(
            localized: "Erasing a simulator deletes its apps, accounts and data for good. The simulator itself stays, as if it were new."
        )
        default: nil
        }
    }

    private static var androidEmulatorsWarning: String {
        String(localized: "The apps, accounts and data inside the chosen emulators are lost when the Trash is emptied. Until then, put the .avd folder and the .ini file back to use them again.")
    }

    /// O que o modo agressivo acrescenta em cada categoria de `categories`, uma
    /// frase por categoria afetada. A Revisão mostra antes de limpar.
    static func aggressiveNotes(for categories: [CleaningCategory]) -> [String] {
        categories.compactMap { category in
            switch category {
            case .docker:
                String(localized: "Docker: every unused image is removed, not only the untagged ones.")
            case .googleCache:
                String(localized: "Google Cache: Chrome's on-device AI models are removed and downloaded again when needed.")
            case .aiModels:
                String(localized: "AI Models: every Ollama and LM Studio model is removed, including the ones you created or imported.")
            case .systemData:
                String(
                    localized: "System Data: the Time Machine local snapshots and caches owned by the system are deleted (asks for your administrator password)."
                )
            case .appLeftovers:
                String(localized: "App Leftovers: the Android SDK goes too when Android Studio isn't installed and there are no emulators.")
            case .dotnetSdks:
                String(localized: ".NET SDKs: out-of-support SDKs and workloads no project uses are removed too.")
            default:
                nil
            }
        }
    }

    /// Texto da confirmação antes de limpar `categories`: o que vai para a
    /// Lixeira, o que sai de vez e o que só o modo agressivo leva.
    static func confirmationMessage(
        for categories: [CleaningCategory],
        sizeText: String,
        aggressiveMode: Bool,
        dockerWipe: Bool
    ) -> String {
        var body: String
        if categories == [.trash] {
            body = String(
                localized: "About \(sizeText) will be freed. Emptying the Trash deletes its items for good — they can't be restored."
            )
        } else {
            body = String(
                localized: "About \(sizeText) will be freed. Whenever possible, items go to the Trash and can be restored from there."
            )
            if categories.count > 1 {
                body += " " + String(localized: "The Trash isn't emptied — empty it afterwards to reclaim that space.")
            }
        }
        if categories.contains(.rustTargets) {
            body += "\n\n" + String(localized: "Rust projects use cargo clean: build artifacts are permanently deleted and rebuilt on the next build.")
        }
        if categories.contains(.cargoBuildCache) {
            body += "\n\n" + String(localized: "The Cargo build cache is permanently deleted: each Rust project compiles its dependencies again on its next build.")
        }
        for warning in categories.compactMap(\.choiceWarning) {
            body += "\n\n" + warning
        }
        let notes = aggressiveMode ? aggressiveNotes(for: categories) : []
        if !notes.isEmpty {
            body += "\n\n" + String(localized: "⚡️ Aggressive mode is on.") + " " + notes.joined(separator: " ")
        }
        if dockerWipe {
            body += "\n\n" + String(
                localized: "⚠️ Docker full cleanup is on: all containers are stopped and removed, along with ALL images and volumes — databases included. This doesn't go to the Trash."
            )
        }
        return body
    }
}

/// Para onde vai o que uma categoria limpa.
enum RemovalMethod {
    /// Vai para o Lixo: dá para restaurar; o espaço volta ao esvaziar.
    case trash
    /// Sai de vez (apagado, `cargo clean`, comandos das ferramentas).
    case permanent
}

enum CleaningGroup: String, CaseIterable, Identifiable {
    case development = "Development"
    case system = "System"
    case apps = "Apps & Browsers"
    case communication = "Communication"
    case media = "Media"
    case jobs = "Jobs"

    /// Nome do grupo na interface, traduzido.
    var title: String {
        switch self {
        case .development: String(localized: "Development")
        case .system: String(localized: "System")
        case .apps: String(localized: "Apps & Browsers")
        case .communication: String(localized: "Communication")
        case .media: String(localized: "Media")
        case .jobs: String(localized: "Jobs")
        }
    }

    var id: String {
        rawValue
    }

    var icon: String {
        switch self {
        case .development: "hammer.fill"
        case .system: "gear"
        case .apps: "app.badge.fill"
        case .communication: "bubble.left.and.bubble.right.fill"
        case .media: "play.circle.fill"
        case .jobs: "bolt.fill"
        }
    }
}

/// Extension para criar cores de hex
extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3: // RGB (12-bit)
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: // RGB (24-bit)
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: // ARGB (32-bit)
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }

        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}
