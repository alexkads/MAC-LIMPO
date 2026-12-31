// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import AppKit
import SwiftUI

/// Início: abre respondendo "quanto dá para liberar?", com a lista do maior
/// para o menor. Clicar numa linha abre os detalhes; limpar passa sempre pela
/// revisão.
struct HomeScreen: View {
    @ObservedObject var viewModel: MenuBarViewModel
    let onOpenDiskXRay: () -> Void
    @Environment(\.popoverStyle) private var style
    @State private var query = ""
    @State private var group: CleaningGroup?
    /// `MACLIMPO_POPOVER_EXPAND=<rawValue>` abre uma linha, para os retratos.
    @State private var expanded = ProcessInfo.processInfo.environment["MACLIMPO_POPOVER_EXPAND"]
        .flatMap(CleaningCategory.init(rawValue:))
    @State private var expandedKept = ProcessInfo.processInfo.environment["MACLIMPO_POPOVER_EXPAND"]
        .flatMap(CleaningCategory.init(rawValue:))
    @State private var showsEmpty = false
    @State private var insight: String?
    @State private var isGeneratingInsight = false

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func visible(_ categories: [CleaningCategory]) -> [CleaningCategory] {
        categories.filter { (group == nil || $0.group == group) && $0.matchesSearch(trimmedQuery) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    runStrip
                    hero
                    searchAndFilters
                    sections
                    JobsHomeSection(viewModel: viewModel)
                    footer
                }
                .padding(.bottom, 14)
            }
            .scrollIndicators(.automatic)
        }
    }

    // MARK: - Cabeçalho

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "trash.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(style.accent)
                .accessibilityHidden(true)
            Text(verbatim: "MAC-LIMPO")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(style.titleFill)
                .shadow(color: style.isNeon ? style.accent.opacity(0.55) : .clear, radius: style.glowRadius)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            HStack(spacing: 6) {
                Button(action: onOpenDiskXRay) {
                    Image(systemName: "rays").frame(width: 18, height: 18)
                }
                .help("Disk X-Ray")
                .accessibilityLabel("Open Disk X-Ray")

                Button(action: viewModel.refresh) {
                    if viewModel.isScanning.values.contains(true) {
                        ProgressView().controlSize(.mini).frame(width: 18, height: 18)
                    } else {
                        Image(systemName: "arrow.clockwise").frame(width: 18, height: 18)
                    }
                }
                .help("Check again")
                .accessibilityLabel("Check again")

                Button {
                    viewModel.screen = .settings
                } label: {
                    Image(systemName: "gearshape").frame(width: 18, height: 18)
                }
                .keyboardShortcut(",", modifiers: .command)
                .help("Settings")
                .accessibilityLabel("Settings")
            }
            .popoverControlButton(style)
            .themedGlassGroup(style.palette, spacing: 6)
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    // MARK: - Limpeza em andamento

    @ViewBuilder
    private var runStrip: some View {
        if let run = viewModel.run, !run.isFinished || viewModel.hasUnseenResult {
            Button(action: viewModel.showResult) {
                HStack(spacing: 10) {
                    if run.isFinished {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(style.success)
                        Text("Cleaning finished: \(Bytes.text(run.freed)) freed")
                    } else {
                        PopoverSpinner()
                        Text("Cleaning… \(run.results.count) of \(run.categories.count)")
                    }
                    Spacer()
                    Text("See").foregroundStyle(style.accent)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(style.accent)
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popoverCard(style)
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
    }

    // MARK: - Resumo

    private var hero: some View {
        let total = viewModel.cleanableTotal
        let count = viewModel.bulkCleanable.count
        let first = viewModel.isFirstScan
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(first ? "Found so far" : "Can free")
                        .font(.system(size: 11, weight: .semibold))
                        .textCase(.uppercase)
                        .tracking(0.6)
                        .foregroundStyle(style.secondary)
                    Text(Bytes.text(total))
                        .font(.system(size: 32, weight: .bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .shadow(color: style.isNeon ? style.accent.opacity(0.5) : .clear, radius: style.glowRadius)
                }
                Spacer()
                Group {
                    if first {
                        Text("\(viewModel.scannedCount) of \(viewModel.services.count)")
                    } else {
                        Text("in ^[\(count) categories](inflect: true)")
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(style.secondary)
                .monospacedDigit()
            }
            .accessibilityElement(children: .combine)

            if first {
                PopoverProgressBar(value: Double(viewModel.scannedCount) / Double(max(1, viewModel.services.count)))
                    .accessibilityElement()
                    .accessibilityLabel("Checking")
                    .accessibilityValue("\(viewModel.scannedCount) of \(viewModel.services.count)")
                Text("The first check takes about a minute. You can review what's already been measured.")
                    .font(.system(size: 12))
                    .foregroundStyle(style.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                DiskBar(total: viewModel.totalDiskSpace, used: viewModel.usedDiskSpace, cleanable: total)
                tip
            }

            Button(action: viewModel.reviewAll) {
                Text(count == 0
                    ? (first ? String(localized: "Nothing measured yet") : String(localized: "Nothing to clean right now"))
                    : (first ? String(localized: "Review what's been measured") : String(localized: "Review and clean")))
                    .frame(maxWidth: .infinity)
            }
            .popoverPrimaryButton(style)
            .disabled(count == 0)
            .keyboardShortcut(.defaultAction)
        }
        .padding(16)
        .popoverCard(style)
        .padding(.horizontal, 12)
    }

    /// A dica: o que pesa mais. Apple Intelligence troca por uma análise local.
    @ViewBuilder
    private var tip: some View {
        if let biggest = viewModel.bulkCleanable.first, viewModel.cleanableTotal > 0 {
            let share = Double(viewModel.size(of: biggest)) / Double(viewModel.cleanableTotal)
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(style.accent)
                    .accessibilityHidden(true)
                Group {
                    if let insight {
                        Text(insight)
                    } else {
                        Text("\(biggest.displayName) is \(share.formatted(.percent.precision(.fractionLength(0)))) of what you can free.")
                    }
                }
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: generateInsight) {
                    if isGeneratingInsight {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "apple.intelligence")
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(style.secondary)
                .disabled(isGeneratingInsight)
                .help("Ask Apple Intelligence for a recommendation")
                .accessibilityLabel("Generate storage recommendation")
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(style.track, in: RoundedRectangle(cornerRadius: max(4, style.cornerRadius - 4)))
        }
    }

    private func generateInsight() {
        guard !isGeneratingInsight else { return }
        isGeneratingInsight = true
        let results = Array(viewModel.scanResults.values)
        let total = viewModel.totalDiskSpace
        let used = viewModel.usedDiskSpace
        Task {
            let service = AppleIntelligenceService.shared
            let availability = await service.availability()
            do {
                insight = try await service.generateStorageInsight(scanResults: results, totalDiskSpace: total, usedDiskSpace: used)
            } catch {
                insight = availability == .available ? error.localizedDescription : availability.message
            }
            isGeneratingInsight = false
        }
    }

    // MARK: - Busca e filtros

    private var searchAndFilters: some View {
        VStack(alignment: .leading, spacing: 8) {
            PopoverSearchField(text: $query)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip(nil, String(localized: "All"), viewModel.cleanable.count)
                    ForEach(CleaningGroup.allCases) { item in
                        chip(item, item.title, viewModel.cleanable.filter { $0.group == item }.count)
                    }
                }
            }
            .accessibilityLabel("Filter by group")
            if !trimmedQuery.isEmpty {
                let matches = viewModel.services.keys.filter { $0.matchesSearch(trimmedQuery) }.count
                Text("^[\(matches) categories](inflect: true) match “\(trimmedQuery)”")
                    .font(.system(size: 12))
                    .foregroundStyle(style.secondary)
                    .padding(.horizontal, 4)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 14)
    }

    private func chip(_ item: CleaningGroup?, _ title: String, _ count: Int) -> some View {
        let on = group == item
        return Button {
            group = item
        } label: {
            HStack(spacing: 6) {
                Text(title)
                Text("\(count)").opacity(0.7).monospacedDigit()
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 11)
            .frame(height: 26)
            .foregroundStyle(on ? (style.isNeon ? style.onAccent : Color(nsColor: .windowBackgroundColor)) : style.text)
            .background(on ? (style.isNeon ? style.accent : style.text) : style.track, in: Capsule())
            .overlay { if style.isNeon, !on { Capsule().strokeBorder(style.accent.opacity(0.4), lineWidth: 1) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: - Seções

    @ViewBuilder
    private var sections: some View {
        let cleanable = visible(viewModel.cleanable)
        let measuring = visible(viewModel.measuring)
        let inUse = visible(viewModel.inUse)
        let permission = visible(viewModel.permissionNeeded)
        let empty = visible(viewModel.empty)

        if !cleanable.isEmpty {
            PopoverSectionHeader(
                title: String(localized: "Can clean · \(cleanable.count)"),
                trailing: String(localized: "largest first")
            )
            VStack(spacing: 0) {
                ForEach(Array(cleanable.enumerated()), id: \.element) { index, category in
                    if index > 0 { Divider().overlay(style.separator) }
                    CleanableRow(
                        viewModel: viewModel,
                        category: category,
                        query: trimmedQuery,
                        largest: viewModel.size(of: viewModel.cleanable.first ?? category),
                        isExpanded: expanded == category,
                        toggle: { expanded = expanded == category ? nil : category }
                    )
                }
            }
            .popoverCard(style)
            .padding(.horizontal, 12)
        }

        if !measuring.isEmpty {
            PopoverSectionHeader(title: String(localized: "Measuring now · \(measuring.count)"))
            VStack(spacing: 0) {
                ForEach(Array(measuring.prefix(6).enumerated()), id: \.element) { index, category in
                    if index > 0 { Divider().overlay(style.separator) }
                    HStack(spacing: 11) {
                        CategoryTile(category: category)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(category.displayName).font(.system(size: 13, weight: .semibold))
                            Text(viewModel.scanningStatus[category] ?? String(localized: "Starting…"))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(style.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 6)
                        PopoverSpinner()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                }
                if measuring.count > 6 {
                    Divider().overlay(style.separator)
                    Text("^[\(measuring.count - 6) more categories](inflect: true) in line")
                        .font(.system(size: 12))
                        .foregroundStyle(style.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                }
            }
            .popoverCard(style)
            .padding(.horizontal, 12)
        }

        if !inUse.isEmpty {
            PopoverSectionHeader(title: String(localized: "In use now · \(inUse.count)"))
            VStack(spacing: 0) {
                ForEach(Array(inUse.enumerated()), id: \.element) { index, category in
                    if index > 0 { Divider().overlay(style.separator) }
                    KeptRow(
                        category: category,
                        result: viewModel.scanResults[category],
                        query: trimmedQuery,
                        isExpanded: expandedKept == category,
                        toggle: { expandedKept = expandedKept == category ? nil : category }
                    )
                }
            }
            .popoverCard(style)
            .padding(.horizontal, 12)
        }

        if !permission.isEmpty {
            PopoverSectionHeader(title: String(localized: "Needs permission · \(permission.count)"))
            VStack(spacing: 0) {
                ForEach(permission) { category in
                    HStack(spacing: 11) {
                        CategoryTile(category: category)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(category.displayName).font(.system(size: 13, weight: .semibold))
                            Text("Give Full Disk Access to measure it")
                                .font(.system(size: 11.5))
                                .foregroundStyle(style.secondary)
                        }
                        Spacer(minLength: 6)
                        Button {
                            PermissionsHelper.openFullDiskAccessSettings()
                        } label: {
                            Label("Allow", systemImage: "lock.open")
                        }
                        .popoverControlButton(style)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
            }
            .popoverCard(style)
            .padding(.horizontal, 12)
        }

        if !empty.isEmpty {
            let open = showsEmpty || !trimmedQuery.isEmpty
            Button {
                showsEmpty.toggle()
            } label: {
                HStack {
                    Text("Nothing to clean · ^[\(empty.count) categories](inflect: true)")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .font(.system(size: 13))
                .foregroundStyle(style.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popoverCard(style)
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .accessibilityValue(open ? String(localized: "Expanded") : String(localized: "Collapsed"))

            if open {
                FlowNames(names: empty.map(\.displayName), query: trimmedQuery)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
        }

        if cleanable.isEmpty, measuring.isEmpty, inUse.isEmpty, permission.isEmpty, empty.isEmpty {
            ContentUnavailableView.search(text: trimmedQuery)
                .padding(.top, 20)
        }
    }

    // MARK: - Rodapé

    private var footer: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack {
                if let finished = viewModel.lastScanFinished {
                    Text("Checked \(finished.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))")
                } else {
                    Text("Checking…")
                }
                Text(verbatim: "·")
                Text("^[\(viewModel.services.count) categories](inflect: true)")
                Spacer()
                if let version = MenuBarView.shortVersion {
                    Text(verbatim: "v\(version)")
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(style.tertiary)
            .monospacedDigit()
            .id(context.date)
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
    }
}

/// Uma linha de "Pode limpar": tamanho, barra relativa à maior e, aberta, os
/// caminhos, como sai e "Limpar só esta".
private struct CleanableRow: View {
    @ObservedObject var viewModel: MenuBarViewModel
    let category: CleaningCategory
    let query: String
    let largest: Int64
    let isExpanded: Bool
    let toggle: () -> Void
    @Environment(\.popoverStyle) private var style
    @State private var hovered = false

    var body: some View {
        let size = viewModel.size(of: category)
        let result = viewModel.scanResults[category]
        let color = style.color(of: category)
        let busy = viewModel.isInRun(category)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 11) {
                    CategoryTile(category: category)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(highlighted(category.displayName, query, color: style.accent.opacity(0.3)))
                            .font(.system(size: 13, weight: .semibold))
                        Text(highlighted(category.description, query, color: style.accent.opacity(0.3)))
                            .font(.system(size: 11.5))
                            .foregroundStyle(style.secondary)
                            .lineLimit(isExpanded ? nil : 1)
                        GeometryReader { proxy in
                            Capsule().fill(style.track)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(color)
                                        .frame(width: max(4, proxy.size.width * Double(size) / Double(max(1, largest))))
                                }
                        }
                        .frame(height: 3)
                        .padding(.top, 2)
                    }
                    Spacer(minLength: 6)
                    if busy {
                        PopoverSpinner()
                    } else {
                        SizeLabel(text: Bytes.text(size), color: color)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(style.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(hovered ? style.track.opacity(0.6) : .clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityValue(isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
            .accessibilityHint("Shows what's inside")

            if isExpanded {
                details(result: result, busy: busy)
                    .padding(.leading, 53)
                    .padding(.trailing, 12)
                    .padding(.bottom, 12)
            }
        }
    }

    private func details(result: ScanResult?, busy: Bool) -> some View {
        let paths = (result?.pathSizes ?? [:]).sorted { $0.value > $1.value }
        let home = NSHomeDirectory()
        return VStack(alignment: .leading, spacing: 7) {
            if category.requiresItemChoice {
                ForEach(result?.choices ?? []) { choiceRow($0, busy: busy) }
            } else if !paths.isEmpty {
                ForEach(paths.prefix(4), id: \.key) { path, size in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(style.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer(minLength: 6)
                        Text(Bytes.text(size)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(style.secondary)
                    }
                }
                if paths.count > 4 {
                    Text("and ^[\(paths.count - 4) more](inflect: true)")
                        .font(.system(size: 11.5)).foregroundStyle(style.tertiary)
                }
            } else if let items = result?.items, !items.isEmpty {
                ForEach(Array(items.prefix(4).enumerated()), id: \.offset) { _, item in
                    Text(item).font(.system(size: 11.5)).foregroundStyle(style.secondary).lineLimit(2)
                }
            }
            // Nas de escolha, o motivo já está na linha de cada item.
            if !category.requiresItemChoice, let kept = result?.keptSummary {
                Label(kept, systemImage: "info.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(style.secondary)
                    .help(result?.helpText(description: category.description) ?? category.description)
            }
            HStack(spacing: 8) {
                RemovalBadge(category: category)
                Spacer(minLength: 0)
                Button(category.requiresItemChoice ? "Review chosen" : "Clean only this") { viewModel.reviewOne(category) }
                    .popoverControlButton(style)
                    .controlSize(.small)
                    .disabled(busy || (category.requiresItemChoice && viewModel.total(of: [category]) == 0))
            }
            .padding(.top, 3)
        }
    }

    private func choiceRow(_ choice: CleaningChoice, busy: Bool) -> some View {
        let on = viewModel.chosenItems.contains(choice.id)
        let blocked = choice.blockedReason != nil
        return Button {
            viewModel.toggleChoice(choice)
        } label: {
            HStack(spacing: 9) {
                PopoverCheckbox(isOn: on, size: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(choice.name).font(.system(size: 12, weight: .semibold))
                    Text(choice.blockedReason ?? choice.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(blocked ? style.warning : style.secondary)
                }
                Spacer(minLength: 6)
                Text(Bytes.text(choice.size)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(style.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(blocked || busy)
        .help(choice.id)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Uma linha de "Em uso agora": quanto ficou e, aberta, cada item com o motivo.
private struct KeptRow: View {
    let category: CleaningCategory
    let result: ScanResult?
    let query: String
    let isExpanded: Bool
    let toggle: () -> Void
    @Environment(\.popoverStyle) private var style
    /// O que cabe sem empurrar o resto da tela para longe.
    private static let limit = 12

    var body: some View {
        let kept = result?.keptItems ?? []
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 11) {
                    CategoryTile(category: category)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(highlighted(category.displayName, query, color: style.accent.opacity(0.3)))
                            .font(.system(size: 13, weight: .semibold))
                        Text("Kept on purpose · open to see why")
                            .font(.system(size: 11.5))
                            .foregroundStyle(style.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Text(Bytes.text(result?.keptSize ?? 0))
                        .font(.system(size: 13)).monospacedDigit()
                        .foregroundStyle(style.secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(style.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityValue(isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))

            if isExpanded {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(kept.prefix(Self.limit).enumerated()), id: \.offset) { _, item in
                        Text(item)
                            .font(.system(size: 11.5))
                            .foregroundStyle(style.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    if kept.count > Self.limit {
                        Text("and ^[\(kept.count - Self.limit) more](inflect: true)")
                            .font(.system(size: 11.5)).foregroundStyle(style.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 53)
                .padding(.trailing, 12)
                .padding(.bottom, 12)
            }
        }
    }
}

/// "Vai para o Lixo" ou "Sai de vez".
struct RemovalBadge: View {
    let category: CleaningCategory
    @Environment(\.popoverStyle) private var style

    var body: some View {
        let permanent = category.removal == .permanent
        Label(permanent ? "Deleted for good" : "Goes to the Trash", systemImage: permanent ? "exclamationmark.triangle.fill" : "trash")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(permanent ? style.warning : style.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(permanent ? style.warning.opacity(0.14) : style.track, in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Os nomes das categorias vazias, em linhas que quebram.
private struct FlowNames: View {
    let names: [String]
    let query: String
    @Environment(\.popoverStyle) private var style

    var body: some View {
        FlowLayout(spacing: 14, lineSpacing: 6) {
            ForEach(names, id: \.self) { name in
                Text(highlighted(name, query, color: style.accent.opacity(0.3)))
                    .font(.system(size: 12))
                    .foregroundStyle(style.tertiary)
            }
        }
    }
}

/// Layout que quebra linha quando falta largura.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += line + lineSpacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(width, widest), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += line + lineSpacing
                x = bounds.minX
                line = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}
