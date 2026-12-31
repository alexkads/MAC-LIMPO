import AppKit
import SwiftUI

/// Telas do popover. A navegação é uma pilha rasa: tudo volta ao Início.
enum PopoverScreen: Equatable {
    case home
    case review
    case cleaning
    case result
    case settings
    case jobs
    /// Nil = job novo.
    case jobEditor(CleaningJob?)
    case jobProposal(String)
    case jobDetail(String)
}

/// Uma limpeza em andamento ou terminada: o que entrou, o que já acabou e
/// quanto cada categoria devia liberar quando ela começou.
struct CleaningRun {
    let categories: [CleaningCategory]
    let estimates: [CleaningCategory: Int64]
    let started: Date
    var running: Set<CleaningCategory> = []
    var results: [CleaningCategory: CleaningResult] = [:]
    var finished: Date?

    var isFinished: Bool { finished != nil }
    var estimatedTotal: Int64 { estimates.values.reduce(0, +) }
    var freed: Int64 { results.values.reduce(0) { $0 + $1.bytesRemoved } }
    var filesRemoved: Int { results.values.reduce(0) { $0 + $1.filesRemoved } }
    /// O que foi para o Lixo nesta limpeza: só volta como espaço livre ao esvaziar.
    var movedToTrash: Int64 {
        results.values.filter { $0.category.removal == .trash }.reduce(0) { $0 + $1.bytesRemoved }
    }

    var duration: TimeInterval {
        (finished ?? Date()).timeIntervalSince(started)
    }

    /// Categorias com erro, na ordem em que entraram.
    var failures: [CleaningResult] {
        categories.compactMap { results[$0] }.filter { !$0.errors.isEmpty }
    }
}

@MainActor
class MenuBarViewModel: ObservableObject {
    @Published var scanResults: [CleaningCategory: ScanResult] = [:]
    @Published var isScanning: [CleaningCategory: Bool] = [:]
    @Published var scanningStatus: [CleaningCategory: String] = [:]
    /// Quando a última verificação completa terminou ("Verificado há 2 min").
    @Published var lastScanFinished: Date?

    @Published var screen: PopoverScreen = .home

    /// Revisão: as categorias oferecidas e as marcadas.
    @Published var reviewCandidates: [CleaningCategory] = []
    @Published var reviewSelection: Set<CleaningCategory> = []
    /// "Não revisar de novo até fechar o app" (nunca vale para o Lixo, para a
    /// limpeza total do Docker nem para o que se escolhe item por item).
    @Published var skipReview = false

    @Published var run: CleaningRun?
    /// A limpeza terminou com o popover em outra tela: o Início avisa.
    @Published var hasUnseenResult = false

    @Published var totalDiskSpace: Int64 = 0
    @Published var usedDiskSpace: Int64 = 0
    @Published var hasFullDiskAccess = PermissionsHelper.hasFullDiskAccess()

    var freeDiskSpace: Int64 { max(0, totalDiskSpace - usedDiskSpace) }

    /// Atualiza automaticamente apenas o espaço em disco de hora em hora.
    private var diskStatsTimer: Timer?

    /// Shared registry used by the UI, App Intents and Apple Intelligence.
    let services = CleaningServiceRegistry.shared.services

    private var observers: [NSObjectProtocol] = []

    init() {
        JobsModel.shared.start()
        refreshDiskStats()
        scanAllCategories()
        startDiskStatsTimer()
        // Um App Intent limpou categorias: mede de novo o que mudou.
        observers.append(NotificationCenter.default.addObserver(
            forName: .macLimpoCategoriesCleaned, object: nil, queue: .main
        ) { [weak self] note in
            let categories = note.userInfo?["categories"] as? [CleaningCategory] ?? []
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshDiskStats()
                for category in categories { self.scanCategory(category) }
                self.scanCategory(.trash)
            }
        })
        // Um agente limpou categorias pelo servidor MCP (outro processo).
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: MCPServer.cleanedNotification, object: nil, queue: .main
        ) { [weak self] note in
            let categories = MCPServer.cleanedCategories(from: note)
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshDiskStats()
                for category in categories { self.scanCategory(category) }
                self.scanCategory(.trash)
            }
        })
        // Ação escolhida numa notificação do fim da limpeza.
        observers.append(NotificationCenter.default.addObserver(
            forName: .macLimpoNotificationAction, object: nil, queue: .main
        ) { [weak self] note in
            guard let action = note.object as? CleaningNotifications.Action else { return }
            MainActor.assumeIsolated { self?.handle(action) }
        })
    }

    func handle(_ action: CleaningNotifications.Action) {
        switch action {
        case .showResult: showResult()
        case .reviewEmptyTrash: reviewEmptyTrash()
        }
    }

    func refreshDiskStats() {
        let helper = FileSystemHelper.shared
        totalDiskSpace = helper.totalDiskSpace()
        usedDiskSpace = totalDiskSpace - helper.availableDiskSpace()
        hasFullDiskAccess = PermissionsHelper.hasFullDiskAccess()
    }

    private func startDiskStatsTimer() {
        diskStatsTimer?.invalidate()
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshDiskStats()
            }
        }
        timer.tolerance = 300
        RunLoop.main.add(timer, forMode: .common)
        diskStatsTimer = timer
    }

    // MARK: - Listas do Início

    /// Dados do Sistema sem Acesso Total ao Disco não dá para medir.
    func needsPermission(_ category: CleaningCategory) -> Bool {
        category == .systemData && !hasFullDiskAccess
    }

    func size(of category: CleaningCategory) -> Int64 {
        scanResults[category]?.estimatedSize ?? 0
    }

    /// O que dá para limpar, do maior para o menor.
    var cleanable: [CleaningCategory] {
        services.keys
            .filter { size(of: $0) > 0 && !needsPermission($0) }
            .sorted { size(of: $0) == size(of: $1) ? $0.displayName < $1.displayName : size(of: $0) > size(of: $1) }
    }

    /// O que entra em "Pode liberar" e em "Revisar e limpar": tudo, menos as
    /// categorias em que se escolhe item por item.
    var bulkCleanable: [CleaningCategory] {
        cleanable.filter { !$0.requiresItemChoice }
    }

    /// Medindo agora.
    var measuring: [CleaningCategory] {
        services.keys.filter { isScanning[$0] == true && scanResults[$0] == nil }.sortedForDisplay()
    }

    /// O que a categoria achou e guardou de propósito (build em andamento…).
    var inUse: [CleaningCategory] {
        services.keys
            .filter { (scanResults[$0]?.keptSize ?? 0) > 0 }
            .sorted { (scanResults[$0]?.keptSize ?? 0) > (scanResults[$1]?.keptSize ?? 0) }
    }

    var permissionNeeded: [CleaningCategory] {
        services.keys.filter(needsPermission).sortedForDisplay()
    }

    /// Medidas, sem nada a limpar.
    var empty: [CleaningCategory] {
        services.keys
            .filter { scanResults[$0] != nil && size(of: $0) == 0 && !needsPermission($0) }
            .sortedForDisplay()
    }

    var scannedCount: Int {
        services.keys.filter { scanResults[$0] != nil || needsPermission($0) }.count
    }

    /// Primeira verificação ainda em curso: o Início mostra o progresso.
    var isFirstScan: Bool {
        scannedCount < services.count
    }

    func total(of categories: some Sequence<CleaningCategory>) -> Int64 {
        ScanResult.totalEstimatedSize(categories.compactMap(reviewed))
    }

    /// O que sai se a categoria for limpa agora: nas de escolha, só os marcados.
    func reviewed(_ category: CleaningCategory) -> ScanResult? {
        guard let result = scanResults[category] else { return nil }
        return category.requiresItemChoice ? result.limited(to: chosenItems) : result
    }

    var cleanableTotal: Int64 {
        total(of: bulkCleanable)
    }

    // MARK: - Escolha item por item

    /// Itens marcados (`CleaningChoice.id`) nas categorias de escolha.
    @Published var chosenItems: Set<String> = []
    /// Os que a pessoa confirmou na Revisão: é o que a limpeza (e o "tentar de
    /// novo") usa, mesmo que as marcas mudem depois.
    private var confirmedItems: Set<String> = []

    func toggleChoice(_ choice: CleaningChoice) {
        if chosenItems.contains(choice.id) {
            chosenItems.remove(choice.id)
        } else if choice.blockedReason == nil {
            chosenItems.insert(choice.id)
        }
    }

    /// Depois de medir de novo: o que sumiu ou foi ligado perde a marca.
    private func pruneChoices(_ result: ScanResult) {
        let gone = result.choices.filter { $0.blockedReason != nil }.map(\.id)
        let known = Set(result.choices.map(\.id))
        chosenItems = chosenItems.intersection(known).subtracting(gone)
    }

    func isInRun(_ category: CleaningCategory) -> Bool {
        guard let run, !run.isFinished else { return false }
        return run.categories.contains(category) && run.results[category] == nil
    }

    // MARK: - Verificação

    /// Evita que atualizações disparadas enquanto um scan ainda está em andamento
    /// criem outra árvore de Tasks. Isso era especialmente problemático nas
    /// categorias com muitos paths: cada rodada extra ficava esperando no
    /// `duGate` e o card permanecia girando por tempo indefinido.
    private var scanAllInProgress = false
    private var scanAllRequestedWhileRunning = false
    /// Categorias pedidas individualmente (ex.: ao fim de uma limpeza) enquanto o
    /// scan completo rodava. Reescaneia só elas depois.
    private var pendingCategoryScans: Set<CleaningCategory> = []

    /// Prazo por categoria. Um scan que não termina deixava `scanAllInProgress`
    /// verdadeiro para sempre: o refresh passava a ser ignorado e só reabrir o
    /// app destravava.
    static let scanDeadline: TimeInterval = 420
    /// Scan mais lento que isto é registrado, para dar pista de qual categoria trava.
    private static let slowScanThreshold: TimeInterval = 60

    /// Máximo de scans simultâneos, dimensionado pelos núcleos do Mac. Limitado a
    /// 8 para não saturar o I/O do disco.
    private let maxConcurrentScans = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))

    func scanAllCategories() {
        guard !scanAllInProgress else {
            scanAllRequestedWhileRunning = true
            return
        }

        scanAllInProgress = true
        // Do maior conhecido para o menor: a lista do Início se completa de cima.
        let categories = services.keys.sorted { size(of: $0) > size(of: $1) }
        Task {
            await withTaskGroup(of: Void.self) { group in
                var next = 0
                let seed = min(maxConcurrentScans, categories.count)
                while next < seed {
                    let category = categories[next]; next += 1
                    group.addTask { await self.performScan(category) }
                }
                while await group.next() != nil {
                    if next < categories.count {
                        let category = categories[next]; next += 1
                        group.addTask { await self.performScan(category) }
                    }
                }
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.scanAllInProgress = false
                let first = self.lastScanFinished == nil
                self.lastScanFinished = Date()
                if first {
                    self.openDevelopmentScreen()
                    LaunchMetrics.shared.firstScanFinished()
                }

                if self.scanAllRequestedWhileRunning {
                    self.scanAllRequestedWhileRunning = false
                    self.pendingCategoryScans.removeAll()
                    self.scanAllCategories()
                } else if !self.pendingCategoryScans.isEmpty {
                    let pending = self.pendingCategoryScans
                    self.pendingCategoryScans.removeAll()
                    for category in pending { self.scanCategory(category) }
                }
            }
        }
    }

    func refresh() {
        refreshDiskStats()
        scanAllCategories()
    }

    func scanCategory(_ category: CleaningCategory) {
        guard !scanAllInProgress else {
            pendingCategoryScans.insert(category)
            return
        }
        guard !(isScanning[category] ?? false) else { return }
        Task { await performScan(category) }
    }

    /// Núcleo awaitable do scan de uma categoria; atualiza o estado no MainActor.
    private func performScan(_ category: CleaningCategory) async {
        guard let service = services[category] else { return }

        await MainActor.run {
            isScanning[category] = true
            scanningStatus[category] = String(localized: "Starting…")
        }

        let started = Date()
        let scanned = await withDeadline(Self.scanDeadline) { [weak self] in
            await service.scanOffPool(progress: { status in
                Task { @MainActor in self?.scanningStatus[category] = status }
            })
        }
        let elapsed = Date().timeIntervalSince(started)
        LaunchMetrics.shared.record(category.rawValue, seconds: elapsed)

        if scanned == nil {
            logger.log("Scan de \(category.rawValue) excedeu \(Int(Self.scanDeadline))s e foi abandonado", level: .error)
        } else if elapsed > Self.slowScanThreshold {
            logger.log("Scan de \(category.rawValue) demorou \(Int(elapsed))s", level: .warning)
        }

        await MainActor.run {
            if let scanned {
                LaunchMetrics.shared.mark("firstCategory")
                scanResults[category] = scanned
                if category.requiresItemChoice { pruneChoices(scanned) }
            } else if scanResults[category] == nil {
                scanResults[category] = ScanResult(
                    category: category, estimatedSize: 0, itemCount: 0, items: [String(localized: "Scan timed out — refresh to retry")]
                )
            }
            isScanning[category] = false
            scanningStatus[category] = nil
        }
    }

    // MARK: - Revisão

    /// "Revisar e limpar": tudo que dá para limpar, marcado como no antigo Clean
    /// All (o Lixo vem desmarcado — esvaziar apaga de vez).
    func reviewAll() {
        review(bulkCleanable, selected: Set(bulkCleanable.filter(\.includedInCleanAll)))
    }

    /// "Limpar só esta".
    func reviewOne(_ category: CleaningCategory) {
        review([category], selected: [category])
    }

    private func review(_ candidates: [CleaningCategory], selected: Set<CleaningCategory>) {
        guard run.map(\.isFinished) ?? true else {
            screen = .cleaning
            return
        }
        let dockerWipe = CleaningOptions.shared.dockerFullCleanup && selected.contains(.docker)
        if skipReview, !dockerWipe, !selected.contains(.trash), !selected.contains(where: \.requiresItemChoice), !selected.isEmpty {
            startCleaning(candidates.filter(selected.contains))
            return
        }
        reviewCandidates = candidates
        reviewSelection = selected
        screen = .review
    }

    func toggleReview(_ category: CleaningCategory) {
        if reviewSelection.contains(category) {
            reviewSelection.remove(category)
        } else {
            reviewSelection.insert(category)
        }
    }

    func confirmReview() {
        let chosen = reviewCandidates.filter(reviewSelection.contains)
        guard !chosen.isEmpty else { return }
        confirmedItems = chosenItems
        startCleaning(chosen)
    }

    // MARK: - Limpeza

    /// Máximo de limpezas simultâneas. Menor que o de scan: deletar é mais pesado
    /// de I/O e alguns services rodam comandos de sistema (Docker, purge).
    private let maxConcurrentCleans = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount))

    func startCleaning(_ categories: [CleaningCategory]) {
        guard !categories.isEmpty, run.map(\.isFinished) ?? true else { return }
        // Dados do Sistema pede Acesso Total ao Disco antes (ou segue sem ele).
        if categories.contains(.systemData), !PermissionsHelper.hasFullDiskAccess() {
            PermissionsHelper.requestFullDiskAccess { [weak self] in
                self?.performRun(categories)
            }
            return
        }
        performRun(categories)
    }

    /// Tenta de novo uma categoria que deu erro (já foi revisada).
    func retry(_ category: CleaningCategory) {
        startCleaning([category])
    }

    private func performRun(_ categories: [CleaningCategory]) {
        var estimates: [CleaningCategory: Int64] = [:]
        for category in categories { estimates[category] = reviewed(category)?.estimatedSize ?? 0 }
        let choices = confirmedItems
        run = CleaningRun(categories: categories, estimates: estimates, started: Date())
        hasUnseenResult = false
        screen = .cleaning

        Task {
            await withTaskGroup(of: CleaningResult?.self) { group in
                var next = 0
                while next < min(maxConcurrentCleans, categories.count) {
                    let category = categories[next]; next += 1
                    run?.running.insert(category)
                    group.addTask { await self.services[category]?.cleanOffPool(choices: choices) }
                }
                while let finished = await group.next() {
                    if let finished {
                        run?.running.remove(finished.category)
                        run?.results[finished.category] = finished
                        scanCategory(finished.category)
                    }
                    if next < categories.count {
                        let category = categories[next]; next += 1
                        run?.running.insert(category)
                        group.addTask { await self.services[category]?.cleanOffPool(choices: choices) }
                    }
                }
            }
            // Um service que sumiu do registro não devolve resultado.
            for category in categories where run?.results[category] == nil {
                run?.results[category] = CleaningResult(category: category)
            }
            run?.running.removeAll()
            run?.finished = Date()
            refreshDiskStats()
            scanCategory(.trash)
            if screen == .cleaning {
                screen = .result
            } else {
                hasUnseenResult = true
            }
            // Popover fechado (ou em outra tela): avisa com ações.
            if let run, screen != .result || AppDelegate.shared?.isPopoverShown != true {
                CleaningNotifications.notifyFinished(run)
            }
            logger.log("Limpeza de \(categories.count) categorias: \(run?.freed ?? 0) bytes em \(Int(run?.duration ?? 0))s", level: .info)
        }
    }

    func showResult() {
        hasUnseenResult = false
        screen = run?.isFinished == true ? .result : .cleaning
    }

    func finishResult() {
        hasUnseenResult = false
        screen = .home
    }

    /// Desenvolvimento: `MACLIMPO_POPOVER_SCREEN=review|cleaning|result|settings`
    /// abre a tela depois da primeira verificação, para os retratos. Em
    /// `cleaning`/`result` a limpeza é de mentira (nada é apagado): monta o
    /// estado com os tamanhos medidos.
    private func openDevelopmentScreen() {
        guard let name = ProcessInfo.processInfo.environment["MACLIMPO_POPOVER_SCREEN"] else { return }
        let picked = Array(cleanable.prefix(6))
        switch name {
        case "review":
            reviewAll()
        case "emulators":
            for choice in scanResults[.androidEmulators]?.choices ?? [] { toggleChoice(choice) }
            reviewOne(.androidEmulators)
        case "settings":
            screen = .settings
        case "jobs":
            screen = .jobs
        case "job-editor":
            screen = .jobEditor(JobsModel.shared.jobs.first)
        case "job-proposal":
            if let proposal = JobsModel.shared.proposals.first { screen = .jobProposal(proposal.id) }
        case "job-detail":
            if let job = JobsModel.shared.jobs.first { screen = .jobDetail(job.id) }
        case "cleaning", "result":
            var estimates: [CleaningCategory: Int64] = [:]
            for category in picked { estimates[category] = size(of: category) }
            var demo = CleaningRun(categories: picked, estimates: estimates, started: Date().addingTimeInterval(-18))
            let done = name == "result" ? picked.count : picked.count / 2
            for (index, category) in picked.prefix(done).enumerated() {
                let errors = name == "result" && index == picked.count - 1
                    ? ["~/Library/Caches/Google/Chrome/Default/Cache: Operation not permitted"] : []
                demo.results[category] = CleaningResult(
                    category: category, bytesRemoved: size(of: category) - (errors.isEmpty ? 0 : size(of: category) / 3),
                    filesRemoved: 214, errors: errors, executionTime: 3
                )
            }
            demo.running = Set(picked.dropFirst(done).prefix(2))
            if name == "result" { demo.finished = Date() }
            run = demo
            screen = name == "result" ? .result : .cleaning
        default:
            break
        }
    }

    /// Esvaziar o Lixo sempre passa pela revisão: apaga de vez.
    func reviewEmptyTrash() {
        reviewCandidates = [.trash]
        reviewSelection = [.trash]
        screen = .review
    }
}

extension CleaningCategory {
    /// Busca do popover: casa o nome traduzido, a descrição traduzida e o
    /// rawValue (inglês), para que termos em inglês continuem funcionando.
    /// Consulta vazia casa tudo.
    func matchesSearch(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return displayName.localizedCaseInsensitiveContains(query)
            || description.localizedCaseInsensitiveContains(query)
            || rawValue.localizedCaseInsensitiveContains(query)
    }
}

extension Sequence<CleaningCategory> {
    /// Ordem de exibição: pelo nome traduzido, como o Finder ordena.
    func sortedForDisplay() -> [CleaningCategory] {
        sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }
}

extension CleaningResult {
    /// Duração da limpeza formatada conforme o idioma/região ("3.2 sec", "3,2 s").
    var executionTimeText: String {
        Duration.seconds(executionTime).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, fractionalPart: .show(length: 1))
        )
    }
}

/// O popover: uma estrutura para todos os temas (o tema muda só a aparência).
/// Início → Revisar → Limpando → Resultado, mais os Ajustes.
struct MenuBarView: View {
    /// "Version 1.3.9 (12)", do Info.plist gerado por `Scripts/bundle-app.sh`.
    /// `nil` no `swift run`, que roda o executável solto, sem bundle.
    static let appVersion: String? = {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String, !short.contains("$(") else { return nil }
        guard let build = info?["CFBundleVersion"] as? String, !build.contains("$(") else {
            return String(localized: "Version \(short)")
        }
        return String(localized: "Version \(short) (\(build))")
    }()

    /// Só o número ("1.3.38"), para o rodapé e os Ajustes.
    static let shortVersion: String? = {
        guard let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              !short.contains("$(") else { return nil }
        return short
    }()

    static let size = CGSize(width: 380, height: 720)

    @StateObject private var viewModel: MenuBarViewModel
    @StateObject private var launchAtLoginService = LaunchAtLoginService()
    @ObservedObject private var cleaningOptions = CleaningOptions.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @ObservedObject private var updater = UpdateChecker.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onOpenDiskXRay: () -> Void

    /// `model`: o do AppDelegate, criado logo na abertura do app para a
    /// verificação já estar pronta (ou adiantada) no primeiro clique. Sem ele
    /// (retratos de desenvolvimento), o popover cria o próprio.
    init(model: MenuBarViewModel? = nil, onOpenDiskXRay: @escaping () -> Void = {}) {
        _viewModel = StateObject(wrappedValue: model ?? MenuBarViewModel())
        self.onOpenDiskXRay = onOpenDiskXRay
    }

    var body: some View {
        let style = PopoverStyle(theme: themeManager.theme, colorScheme: colorScheme)
        ZStack {
            style.background
            VStack(spacing: 0) {
                UpdateBanner(updater: updater)
                screen(style)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .foregroundStyle(style.text)
        .tint(style.accent)
        .fontDesign(themeManager.palette.fontDesign)
        .environment(\.popoverStyle, style)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: viewModel.screen)
        .animation(.easeInOut(duration: 0.35), value: themeManager.theme)
        .animation(.easeInOut(duration: 0.25), value: updater.state)
        .animation(.easeInOut(duration: 0.25), value: updater.dismissedVersion)
        .onChange(of: cleaningOptions.aggressiveMode) { _, _ in
            // As estimativas mudam com o modo agressivo; re-escaneia para refletir.
            viewModel.scanAllCategories()
        }
        .onChange(of: cleaningOptions.dockerFullCleanup) { _, _ in
            viewModel.scanCategory(.docker)
        }
    }

    @ViewBuilder
    private func screen(_ style: PopoverStyle) -> some View {
        switch viewModel.screen {
        case .home:
            HomeScreen(viewModel: viewModel, onOpenDiskXRay: onOpenDiskXRay)
                .transition(.opacity)
        case .review:
            ReviewScreen(viewModel: viewModel, cleaningOptions: cleaningOptions)
                .transition(.move(edge: .trailing).combined(with: .opacity))
        case .cleaning:
            CleaningScreen(viewModel: viewModel)
                .transition(.opacity)
        case .result:
            ResultScreen(viewModel: viewModel)
                .transition(.opacity)
        case .settings:
            SettingsScreen(
                viewModel: viewModel,
                launchAtLogin: launchAtLoginService,
                cleaningOptions: cleaningOptions,
                themeManager: themeManager,
                updater: updater,
                onOpenDiskXRay: onOpenDiskXRay
            )
            .transition(.move(edge: .trailing).combined(with: .opacity))
        case .jobs:
            JobsScreen(viewModel: viewModel)
                .transition(.move(edge: .trailing).combined(with: .opacity))
        case let .jobEditor(job):
            JobEditorScreen(viewModel: viewModel, original: job)
                .id(job?.id ?? "new")
                .transition(.move(edge: .trailing).combined(with: .opacity))
        case let .jobProposal(id):
            JobProposalScreen(viewModel: viewModel, proposalID: id)
                .transition(.move(edge: .trailing).combined(with: .opacity))
        case let .jobDetail(id):
            JobDetailScreen(viewModel: viewModel, jobID: id)
                .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }
}
