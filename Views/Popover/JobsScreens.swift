// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import AppKit
import SwiftUI

// MARK: - Peças comuns

/// Ícone de um job: as iniciais num quadrado.
struct JobTile: View {
    let job: CleaningJob
    var size: CGFloat = 30
    @Environment(\.popoverStyle) private var style

    var body: some View {
        Text(verbatim: job.initials.isEmpty ? "J" : job.initials)
            .font(.system(size: size * 0.4, weight: .bold))
            .foregroundStyle(style.accent)
            .frame(width: size, height: size)
            .background(style.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: size * 0.27))
            .accessibilityHidden(true)
    }
}

/// Etiquetas de um job: origem, como sai, quando, agentes.
struct JobTags: View {
    let job: CleaningJob
    @Environment(\.popoverStyle) private var style

    var body: some View {
        HStack(spacing: 5) {
            ForEach(tags, id: \.self) { tag in
                Text(tag)
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(style.track, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var tags: [String] {
        var tags: [String] = [job.origin.by == "template" ? String(localized: "Ready-made")
            : job.origin.by == "agent" ? String(localized: "From an agent") : String(localized: "Yours")]
        tags.append(job.removal.label)
        tags.append(job.schedule.label)
        if job.access.agentsRunWithoutAsking { tags.append(String(localized: "Agents can run")) }
        return tags
    }
}

extension CleaningJob.Removal {
    var label: String {
        switch self {
        case .trash: String(localized: "Trash")
        case .delete: String(localized: "For good")
        case .command: String(localized: "Command")
        }
    }

    var help: String {
        switch self {
        case .trash: String(localized: "Goes to the Trash: it can be undone, but space only comes back when the Trash is emptied.")
        case .delete: String(localized: "Deleted for good, like a cache that rebuilds itself. Review always shows it in red.")
        case .command: String(localized: "Runs a command without a shell (separate arguments). The places above are only measured.")
        }
    }
}

extension CleaningJob.Schedule {
    var label: String {
        if let weekly, let when = CleaningJob.parseWeekly(weekly) {
            let day = Calendar.current.weekdaySymbols[when.weekday - 1]
            return String(localized: "Every \(day)")
        }
        if let lowSpaceGB { return String(localized: "Under \(lowSpaceGB) GB free") }
        return String(localized: "Manual")
    }
}

/// Lista de itens de uma prévia (os três maiores + o resto).
struct JobPreviewCard: View {
    let preview: JobPreview?
    var title: LocalizedStringKey = "Preview now"
    @Environment(\.popoverStyle) private var style

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 13, weight: .semibold))
                Spacer()
                if let preview {
                    Text(verbatim: "\(Bytes.text(preview.total)) · \(preview.items.count)")
                        .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            if let blocked = preview?.blocked {
                Label(blocked, systemImage: "pause.circle").font(.system(size: 12)).foregroundStyle(style.warning)
            }
            ForEach(Array((preview?.items ?? []).prefix(3).enumerated()), id: \.offset) { _, item in
                HStack {
                    Text(verbatim: (item.path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(Bytes.text(item.size)).monospacedDigit()
                }
                .font(.system(size: 12))
                .foregroundStyle(style.secondary)
            }
            if let preview, preview.items.count > 3 {
                let rest = preview.items.dropFirst(3).reduce(Int64(0)) { $0 + $1.size }
                Text("+ \(preview.items.count - 3) more · \(Bytes.text(rest))")
                    .font(.system(size: 12)).foregroundStyle(style.secondary)
            }
            if let preview, !preview.kept.isEmpty {
                Text("Staying: \(preview.kept.count) (\(preview.kept.first?.reason ?? ""))")
                    .font(.system(size: 11.5)).foregroundStyle(style.secondary)
            }
        }
        .padding(12)
        .popoverCard(style)
    }
}

// MARK: - Início

/// No Início: propostas e pedidos de agentes, e os jobs com o tamanho.
struct JobsHomeSection: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @ObservedObject var model = JobsModel.shared
    @Environment(\.popoverStyle) private var style

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.requests) { request in
                banner(
                    title: String(localized: "\(request.client ?? "An agent") wants to run a job"),
                    detail: model.job(id: request.jobID)?.name ?? request.jobID,
                    action: String(localized: "Review")
                ) { viewModel.screen = .jobDetail(request.jobID) }
            }
            ForEach(model.proposals.prefix(2), id: \.id) { proposal in
                banner(
                    title: String(localized: "\(proposal.origin.client ?? "An agent") proposed a job"),
                    detail: String(localized: "“\(proposal.name)”. Nothing runs until you approve it."),
                    action: String(localized: "Review")
                ) { viewModel.screen = .jobProposal(proposal.id) }
            }

            PopoverSectionHeader(title: String(localized: "Your jobs · \(model.jobs.count)"))
            VStack(spacing: 0) {
                ForEach(Array(model.jobs.enumerated()), id: \.element.id) { index, job in
                    if index > 0 { Divider().overlay(style.separator) }
                    Button { viewModel.screen = .jobDetail(job.id) } label: {
                        HStack(spacing: 10) {
                            JobTile(job: job)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: job.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                                Text(verbatim: "\(job.removal.label) · \(job.schedule.label)")
                                    .font(.system(size: 11.5)).foregroundStyle(style.secondary)
                            }
                            Spacer(minLength: 6)
                            if model.running.contains(job.id) {
                                ProgressView().controlSize(.small)
                            } else if let preview = model.previews[job.id] {
                                SizeLabel(text: Bytes.text(preview.total))
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if !model.jobs.isEmpty { Divider().overlay(style.separator) }
                Button { viewModel.screen = .jobs } label: {
                    HStack {
                        Image(systemName: model.jobs.isEmpty ? "plus" : "slider.horizontal.3")
                        Text(model.jobs.isEmpty ? "Add a job for something only your Mac has" : "Manage jobs")
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(style.accent)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .popoverCard(style)
            .padding(.horizontal, 12)
        }
        .onAppear { model.refreshPreviews() }
    }

    private func banner(title: String, detail: String, action: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").foregroundStyle(style.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(.system(size: 12.5, weight: .semibold))
                    Text(verbatim: detail).font(.system(size: 11.5)).foregroundStyle(style.secondary).lineLimit(2)
                }
                Spacer(minLength: 6)
                Text(verbatim: action).font(.system(size: 12, weight: .semibold)).foregroundStyle(style.accent)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popoverCard(style)
        .overlay { RoundedRectangle(cornerRadius: style.cornerRadius).strokeBorder(style.accent.opacity(0.5), lineWidth: 1) }
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }
}

// MARK: - Jobs e galeria

struct JobsScreen: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @ObservedObject var model = JobsModel.shared
    @State private var gallery = false
    @Environment(\.popoverStyle) private var style

    var body: some View {
        VStack(spacing: 0) {
            PopoverBackBar(title: "Jobs", onBack: { viewModel.screen = .home }) {
                Button { viewModel.screen = .jobEditor(nil) } label: {
                    Label("New Job", systemImage: "plus").font(.system(size: 12, weight: .semibold))
                }
                .popoverPrimaryButton(style)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Cleanups that only make sense on your Mac. Each job says where to look, what may go and how — and does only what its preview shows.")
                        .font(.system(size: 12)).foregroundStyle(style.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Picker("", selection: $gallery) {
                        Text("Your jobs · \(model.jobs.count)").tag(false)
                        Text("Ready-made").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if let error = model.lastError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12)).foregroundStyle(style.danger)
                    }
                    if gallery { galleryList } else { mine }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
            }
        }
        .onAppear { model.reload() }
    }

    private var mine: some View {
        VStack(spacing: 0) {
            if model.jobs.isEmpty {
                Text("No jobs yet. Start from a ready-made one or create your own; agents can also propose jobs through MCP.")
                    .font(.system(size: 12)).foregroundStyle(style.secondary)
                    .padding(12)
            }
            ForEach(Array(model.jobs.enumerated()), id: \.element.id) { index, job in
                if index > 0 { Divider().overlay(style.separator) }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        JobTile(job: job)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: job.name).font(.system(size: 13.5, weight: .semibold))
                            Text(verbatim: job.locations.map(\.path).joined(separator: ", "))
                                .font(.system(size: 11.5)).foregroundStyle(style.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 6)
                        Button("Edit") { viewModel.screen = .jobEditor(job) }.buttonStyle(.link).font(.system(size: 12))
                    }
                    JobTags(job: job).padding(.leading, 40)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .contentShape(Rectangle())
                .onTapGesture { viewModel.screen = .jobDetail(job.id) }
            }
            Divider().overlay(style.separator)
            HStack(spacing: 16) {
                Button("Import .json…", action: model.importJob).buttonStyle(.link)
                Button("Open Jobs Folder", action: model.openFolder).buttonStyle(.link)
                Spacer()
            }
            .font(.system(size: 12))
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .popoverCard(style)
    }

    private var galleryList: some View {
        let found = JobTemplates.all.filter { model.foundOnThisMac($0) }
        let absent = JobTemplates.all.filter { !model.foundOnThisMac($0) }
        return VStack(alignment: .leading, spacing: 8) {
            if !found.isEmpty {
                Text("FOUND ON YOUR MAC").font(.system(size: 11, weight: .semibold)).foregroundStyle(style.secondary)
                ForEach(found, id: \.job.id) { template in templateRow(template) }
            }
            if !absent.isEmpty {
                Text("NOT INSTALLED HERE").font(.system(size: 11, weight: .semibold)).foregroundStyle(style.secondary)
                    .padding(.top, 4)
                ForEach(absent, id: \.job.id) { template in templateRow(template) }
            }
            Text("Ready-made jobs ship with the app and are reviewed in the repository. If you used one of the old categories, it's already active, and its old name still works in MCP.")
                .font(.system(size: 11.5)).foregroundStyle(style.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func templateRow(_ template: JobTemplates.Template) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: template.job.name).font(.system(size: 13.5, weight: .semibold))
                Text(verbatim: template.summary).font(.system(size: 11.5)).foregroundStyle(style.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if model.isActive(template) {
                Label("Active", systemImage: "checkmark").font(.system(size: 12)).foregroundStyle(style.success)
            } else {
                Button("Add") { model.lastError = model.add(template: template) }
                    .popoverControlButton(style)
            }
        }
        .padding(12)
        .popoverCard(style)
    }
}

// MARK: - Editor

struct JobEditorScreen: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @ObservedObject var model = JobsModel.shared
    let original: CleaningJob?

    @State private var job: CleaningJob
    @State private var patterns: String
    @State private var commandText: String
    @State private var preview: JobPreview?
    @State private var problem: String?
    @State private var previewTask: Task<Void, Never>?
    @State private var confirmDelete = false
    @Environment(\.popoverStyle) private var style

    init(viewModel: MenuBarViewModel, original: CleaningJob?) {
        self.viewModel = viewModel
        self.original = original
        let start = original ?? CleaningJob(id: "", name: "", locations: [])
        _job = State(initialValue: start)
        _patterns = State(initialValue: start.locations.first?.match.joined(separator: ", ") ?? "")
        _commandText = State(initialValue: (start.command ?? []).joined(separator: " "))
    }

    var body: some View {
        VStack(spacing: 0) {
            PopoverBackBar(title: original == nil ? "New Job" : "Edit Job", onBack: { viewModel.screen = .jobs }) {
                if original != nil {
                    Button("Export .json") { model.export(job) }.buttonStyle(.link).font(.system(size: 12))
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    nameCard
                    section("WHERE TO LOOK")
                    whereCard
                    section("WHAT MAY GO")
                    rulesCard
                    section("HOW IT GOES")
                    removalCard
                    section("WHEN")
                    scheduleCard
                    section("WHO CAN RUN IT")
                    accessCard
                    JobPreviewCard(preview: preview).padding(.horizontal, 12).padding(.top, 12)
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12)).foregroundStyle(style.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 14).padding(.top, 10)
                    }
                    if original != nil {
                        Button("Delete Job", role: .destructive) { confirmDelete = true }
                            .buttonStyle(.link).foregroundStyle(style.danger).font(.system(size: 12))
                            .padding(.horizontal, 14).padding(.top, 12)
                            .confirmationDialog("Delete “\(job.name)”?", isPresented: $confirmDelete) {
                                Button("Delete", role: .destructive) {
                                    if let original { model.delete(original) }
                                    viewModel.screen = .jobs
                                }
                            }
                    }
                }
                .padding(.bottom, 14)
            }
            HStack(spacing: 8) {
                Button("Cancel") { viewModel.screen = .jobs }.popoverControlButton(style)
                Spacer()
                Button("Save Job", action: save).popoverPrimaryButton(style).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
        }
        .onAppear(perform: schedulePreview)
        .onChange(of: job) { _, _ in schedulePreview() }
        .onChange(of: patterns) { _, _ in applyPatterns() }
        .onChange(of: commandText) { _, _ in applyCommand() }
    }

    private func section(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(style.secondary)
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
    }

    private var nameCard: some View {
        HStack(spacing: 10) {
            JobTile(job: job, size: 38)
            TextField("Name", text: $job.name).textFieldStyle(.roundedBorder)
        }
        .padding(12)
        .popoverCard(style)
        .padding(.horizontal, 12)
    }

    private var whereCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(job.locations.enumerated()), id: \.offset) { index, location in
                if index > 0 { Divider().overlay(style.separator) }
                HStack(spacing: 8) {
                    Image(systemName: "folder").foregroundStyle(style.secondary)
                    Text(verbatim: location.path).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Picker("", selection: $job.locations[index].select) {
                        Text("Items inside").tag(CleaningJob.Location.Select.children)
                        Text("Files").tag(CleaningJob.Location.Select.files)
                        Text("The folder itself").tag(CleaningJob.Location.Select.itself)
                    }
                    .labelsHidden().fixedSize()
                    Button { job.locations.remove(at: index) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(String(localized: "Remove \(location.path)"))
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            if !job.locations.isEmpty { Divider().overlay(style.separator) }
            HStack(spacing: 8) {
                Text("Names").font(.system(size: 12)).foregroundStyle(style.secondary).frame(width: 60, alignment: .leading)
                TextField("*.mov, *.log (empty = all)", text: $patterns).textFieldStyle(.roundedBorder)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Toggle("Include subfolders", isOn: Binding(
                get: { job.locations.contains(where: \.recursive) },
                set: { on in for index in job.locations.indices { job.locations[index].recursive = on } }
            ))
            .toggleStyle(.switch).font(.system(size: 13))
            .padding(.horizontal, 12).padding(.vertical, 6)
            Divider().overlay(style.separator)
            HStack {
                Button("Add Folder…", action: addFolder).buttonStyle(.link)
                Spacer()
                Text("Your whole home, / and ~/Library are refused.").foregroundStyle(style.secondary)
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 12).padding(.vertical, 9)
        }
        .popoverCard(style)
        .padding(.horizontal, 12)
    }

    private var rulesCard: some View {
        VStack(spacing: 0) {
            numberRule("Untouched for more than (days)", value: $job.rules.olderThanDays, fallback: 30)
            Divider().overlay(style.separator)
            numberRule("Keep the newest", value: $job.rules.keepNewest, fallback: 1)
            Divider().overlay(style.separator)
            numberRule("Larger than (MB)", value: Binding(
                get: { job.rules.minSize.map { Int($0 / 1_000_000) } },
                set: { job.rules.minSize = $0.map { Int64($0) * 1_000_000 } }
            ), fallback: 100)
            Divider().overlay(style.separator)
            textRule("Only if this file is next to it", value: $job.rules.requiresSibling, placeholder: "package.json")
            Divider().overlay(style.separator)
            textRule("Skip while this app is open", value: Binding(
                get: { job.rules.skipIfAppRunning.first },
                set: { job.rules.skipIfAppRunning = $0.map { [$0] } ?? [] }
            ), placeholder: "com.apple.FinalCut")
        }
        .popoverCard(style)
        .padding(.horizontal, 12)
    }

    private func numberRule(_ title: LocalizedStringKey, value: Binding<Int?>, fallback: Int) -> some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { value.wrappedValue != nil }, set: { value.wrappedValue = $0 ? fallback : nil })) {
                Text(title).font(.system(size: 13))
            }
            .toggleStyle(.checkbox)
            Spacer()
            if value.wrappedValue != nil {
                TextField("", value: Binding(get: { value.wrappedValue ?? fallback }, set: { value.wrappedValue = max(0, $0) }),
                          format: .number)
                    .textFieldStyle(.roundedBorder).frame(width: 64).multilineTextAlignment(.trailing)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
    }

    private func textRule(_ title: LocalizedStringKey, value: Binding<String?>, placeholder: String) -> some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { value.wrappedValue != nil }, set: { value.wrappedValue = $0 ? "" : nil })) {
                Text(title).font(.system(size: 13))
            }
            .toggleStyle(.checkbox)
            Spacer()
            if value.wrappedValue != nil {
                TextField(placeholder, text: Binding(get: { value.wrappedValue ?? "" }, set: { value.wrappedValue = $0 }))
                    .textFieldStyle(.roundedBorder).frame(width: 130)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
    }

    private var removalCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $job.removal) {
                ForEach(CleaningJob.Removal.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            Text(job.removal.help).font(.system(size: 11.5)).foregroundStyle(job.removal == .trash ? style.secondary : style.warning)
                .fixedSize(horizontal: false, vertical: true)
            if job.removal == .command {
                TextField("func extensions clean", text: $commandText)
                    .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
            }
        }
        .padding(12)
        .popoverCard(style)
        .padding(.horizontal, 12)
    }

    private var scheduleCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: Binding(
                get: { job.schedule.weekly != nil ? 1 : job.schedule.lowSpaceGB != nil ? 2 : 0 },
                set: { mode in
                    job.schedule = mode == 1 ? .init(weekly: "mon 09:00") : mode == 2 ? .init(lowSpaceGB: 20) : .init()
                }
            )) {
                Text("When I say").tag(0)
                Text("Weekly").tag(1)
                Text("Low space").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden()
            if let weekly = job.schedule.weekly, let when = CleaningJob.parseWeekly(weekly) {
                HStack {
                    Picker("Day", selection: Binding(
                        get: { when.weekday },
                        set: { job.schedule.weekly = Self.weekly(day: $0, hour: when.hour, minute: when.minute) }
                    )) {
                        ForEach(1...7, id: \.self) { Text(Calendar.current.weekdaySymbols[$0 - 1]).tag($0) }
                    }
                    Picker("Hour", selection: Binding(
                        get: { when.hour },
                        set: { job.schedule.weekly = Self.weekly(day: when.weekday, hour: $0, minute: 0) }
                    )) {
                        ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
                    }
                }
                .font(.system(size: 12))
            }
            if job.schedule.lowSpaceGB != nil {
                HStack {
                    Text("When free space is under (GB)").font(.system(size: 12))
                    Spacer()
                    TextField("", value: Binding(get: { job.schedule.lowSpaceGB ?? 20 }, set: { job.schedule.lowSpaceGB = max(1, $0) }),
                              format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 56)
                }
            }
        }
        .padding(12)
        .popoverCard(style)
        .padding(.horizontal, 12)
    }

    static func weekly(day: Int, hour: Int, minute: Int) -> String {
        let days = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        return "\(days[max(0, min(6, day - 1))]) \(String(format: "%02d:%02d", hour, minute))"
    }

    private var accessCard: some View {
        VStack(spacing: 0) {
            accessRow("In the menu", detail: "Shows in Review like the other categories.", isOn: $job.access.popover)
            Divider().overlay(style.separator)
            accessRow("Agents can see and preview", detail: "jobs_list and job_preview over MCP.", isOn: $job.access.agentsPreview)
            Divider().overlay(style.separator)
            accessRow("Agents can run without asking",
                      detail: "Off: MAC-LIMPO asks you each time an agent calls job_run.",
                      isOn: $job.access.agentsRunWithoutAsking)
        }
        .popoverCard(style)
        .padding(.horizontal, 12)
    }

    private func accessRow(_ title: LocalizedStringKey, detail: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(style.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    // MARK: Ações

    private func applyPatterns() {
        let list = patterns.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for index in job.locations.indices { job.locations[index].match = list }
    }

    private func applyCommand() {
        job.command = commandText.split(separator: " ").map(String.init)
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")
        NSApp.activate()
        panel.begin { response in
            guard response == .OK else { return }
            let home = NSHomeDirectory()
            for url in panel.urls {
                let path = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
                let match = patterns.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                job.locations.append(.init(path: String(path), select: match.isEmpty ? .children : .files, match: match))
            }
        }
    }

    private func schedulePreview() {
        previewTask?.cancel()
        let draft = job
        problem = draft.locations.isEmpty ? nil : draft.problem()?.message
        previewTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, !draft.locations.isEmpty else {
                preview = nil
                return
            }
            let result = await JobRunner().preview(draft)
            if !Task.isCancelled { preview = result }
        }
    }

    private func save() {
        var final = job
        if final.id.isEmpty { final.id = model.store.freeID(for: final.name) }
        if final.origin.created == nil { final.origin.created = Date() }
        if let message = model.save(final, replacing: original?.id) {
            problem = message
        } else {
            viewModel.screen = .jobs
            viewModel.scanCategory(.customJobs)
        }
    }
}

// MARK: - Proposta de agente

struct JobProposalScreen: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @ObservedObject var model = JobsModel.shared
    let proposalID: String
    @State private var preview: JobPreview?
    @State private var allowAgents = false
    @State private var problem: String?
    @Environment(\.popoverStyle) private var style

    private var proposal: CleaningJob? { model.proposals.first { $0.id == proposalID } }

    var body: some View {
        VStack(spacing: 0) {
            PopoverBackBar(title: "Proposed Job", onBack: { viewModel.screen = .home })
            if let proposal {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Via MCP · \(proposal.origin.client ?? String(localized: "an agent"))")
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(style.accent)
                            Text(verbatim: proposal.name).font(.system(size: 16, weight: .bold))
                            if let reason = proposal.origin.reason {
                                Text("Reason given by the agent: “\(reason)”").font(.system(size: 12.5))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Text("That's the agent's text, not MAC-LIMPO's. What counts is below.")
                                .font(.system(size: 11.5)).foregroundStyle(style.secondary)
                        }
                        .padding(12)
                        .popoverCard(style)

                        VStack(alignment: .leading, spacing: 0) {
                            fact("Where", proposal.locations.map { "\($0.path) (\($0.select.rawValue))" }.joined(separator: "\n"))
                            if let sibling = proposal.rules.requiresSibling { fact("Only next to", sibling) }
                            fact("Rules", rulesText(proposal))
                            fact("How it goes", proposal.removal == .command
                                 ? "\(proposal.removal.label): \((proposal.command ?? []).joined(separator: " "))" : proposal.removal.label,
                                 warning: proposal.removal != .trash)
                            fact("When", proposal.schedule.label)
                        }
                        .popoverCard(style)

                        JobPreviewCard(preview: preview, title: "Preview on your Mac")

                        if let problem {
                            Label(problem, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(style.danger)
                        }
                        Toggle("Let agents run this job without asking", isOn: $allowAgents)
                            .toggleStyle(.checkbox).font(.system(size: 12.5))
                        HStack(spacing: 8) {
                            Button("Decline", role: .destructive) {
                                model.reject(proposal)
                                viewModel.screen = .home
                            }
                            .popoverControlButton(style)
                            Button("Edit") {
                                var draft = proposal
                                draft.origin.by = "agent"
                                model.reject(proposal)
                                viewModel.screen = .jobEditor(draft)
                            }
                            .popoverControlButton(style)
                            Spacer()
                            Button("Approve") {
                                problem = model.approve(proposal, allowAgentsToRun: allowAgents)
                                if problem == nil {
                                    viewModel.screen = .jobs
                                    viewModel.scanCategory(.customJobs)
                                }
                            }
                            .popoverPrimaryButton(style)
                        }
                        Text("Approving only creates the job. Running it is another step.")
                            .font(.system(size: 11.5)).foregroundStyle(style.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 14)
                }
                .task(id: proposal.id) { preview = await JobRunner().preview(proposal) }
            } else {
                Text("This proposal was already handled.").foregroundStyle(style.secondary).padding()
                Spacer()
            }
        }
    }

    private func fact(_ key: LocalizedStringKey, _ value: String, warning: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(key).foregroundStyle(style.secondary).frame(width: 86, alignment: .leading)
            Text(verbatim: value).foregroundStyle(warning ? style.warning : style.text)
                .fontWeight(warning ? .semibold : .regular)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func rulesText(_ job: CleaningJob) -> String {
        var parts: [String] = []
        if let days = job.rules.olderThanDays { parts.append(String(localized: "untouched for \(days) days")) }
        if let keep = job.rules.keepNewest { parts.append(String(localized: "keeps the newest \(keep)")) }
        if let size = job.rules.minSize { parts.append(String(localized: "larger than \(Bytes.text(size))")) }
        if !job.rules.skipIfAppRunning.isEmpty {
            parts.append(String(localized: "skips while \(job.rules.skipIfAppRunning.joined(separator: ", ")) is open"))
        }
        return parts.isEmpty ? String(localized: "none") : parts.joined(separator: "; ")
    }
}

// MARK: - Detalhe, pedido e histórico

struct JobDetailScreen: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @ObservedObject var model = JobsModel.shared
    let jobID: String
    @State private var preview: JobPreview?
    @State private var confirmRun = false
    @State private var lastResult: CleaningResult?
    @Environment(\.popoverStyle) private var style

    private var job: CleaningJob? { model.job(id: jobID) }
    private var request: JobStore.RunRequest? { model.requests.first { $0.jobID == jobID } }

    var body: some View {
        VStack(spacing: 0) {
            PopoverBackBar(title: LocalizedStringKey(job?.name ?? jobID), onBack: { viewModel.screen = .home }) {
                if let job {
                    Button("Edit") { viewModel.screen = .jobEditor(job) }.buttonStyle(.link).font(.system(size: 12))
                }
            }
            if let job {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let request { requestCard(request, job: job) }
                        JobTags(job: job)
                        JobPreviewCard(preview: preview)
                        if model.running.contains(job.id) {
                            HStack { ProgressView().controlSize(.small); Text("Running…") }.font(.system(size: 12.5))
                        } else if request == nil {
                            Button { confirmRun = true } label: {
                                Text("Run Now").frame(maxWidth: .infinity)
                            }
                            .popoverPrimaryButton(style)
                            .disabled((preview?.items.isEmpty ?? true) && job.removal != .command)
                            .confirmationDialog(runQuestion(job), isPresented: $confirmRun) {
                                Button(job.removal == .trash ? "Move to Trash" : "Run", role: job.removal == .trash ? nil : .destructive) {
                                    Task {
                                        lastResult = await model.run(job)
                                        preview = model.previews[job.id]
                                    }
                                }
                            }
                        }
                        if let lastResult {
                            Text("Freed \(Bytes.text(lastResult.bytesRemoved)) · \(lastResult.filesRemoved) items")
                                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(style.success)
                            ForEach(lastResult.errors, id: \.self) { Text(verbatim: $0).font(.system(size: 11.5)).foregroundStyle(style.danger) }
                        }
                        history(job)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 14)
                }
                .task(id: job) { preview = await model.preview(job) }
            } else {
                Text("This job no longer exists.").foregroundStyle(style.secondary).padding()
                Spacer()
            }
        }
    }

    private func runQuestion(_ job: CleaningJob) -> String {
        let size = Bytes.text(preview?.total ?? 0)
        return switch job.removal {
        case .trash: String(localized: "Move \(size) to the Trash?")
        case .delete: String(localized: "Delete \(size) for good?")
        case .command: String(localized: "Run “\((job.command ?? []).joined(separator: " "))”?")
        }
    }

    private func requestCard(_ request: JobStore.RunRequest, job: CleaningJob) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Asked over MCP · \(request.client ?? String(localized: "an agent"))")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(style.accent)
            Text("Wants to run this job. By the preview, \(Bytes.text(preview?.total ?? 0)) would go (\(job.removal.label)).")
                .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Not Now") { Task { await model.answer(request, run: false) } }.popoverControlButton(style)
                Spacer()
                Button("Run") {
                    Task {
                        await model.answer(request, run: true)
                        preview = model.previews[job.id]
                    }
                }
                .popoverPrimaryButton(style)
            }
            Text("Without an answer in 10 minutes, the request expires.").font(.system(size: 11)).foregroundStyle(style.secondary)
        }
        .padding(12)
        .popoverCard(style)
        .overlay { RoundedRectangle(cornerRadius: style.cornerRadius).strokeBorder(style.accent.opacity(0.5), lineWidth: 1) }
    }

    private func history(_ job: CleaningJob) -> some View {
        let runs = model.store.runs(of: job.id)
        return VStack(alignment: .leading, spacing: 6) {
            Text("HISTORY").font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(style.secondary)
            VStack(spacing: 0) {
                if runs.isEmpty {
                    Text("Not run yet.").font(.system(size: 12)).foregroundStyle(style.secondary).padding(12)
                }
                ForEach(Array(runs.prefix(10).enumerated()), id: \.offset) { index, run in
                    if index > 0 { Divider().overlay(style.separator) }
                    HStack(spacing: 10) {
                        Circle().fill(run.errors.isEmpty ? style.success : style.warning).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(run.finished.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 12.5, weight: .semibold))
                            Text(verbatim: whoRan(run.by)).font(.system(size: 11.5)).foregroundStyle(style.secondary)
                        }
                        Spacer()
                        Text(Bytes.text(run.freedBytes)).font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }
            }
            .popoverCard(style)
        }
    }

    private func whoRan(_ by: String) -> String {
        if by == "schedule" { return String(localized: "Scheduled") }
        if by.hasPrefix("agent:") { return String(localized: "\(String(by.dropFirst(6))) over MCP") }
        return String(localized: "You")
    }
}
