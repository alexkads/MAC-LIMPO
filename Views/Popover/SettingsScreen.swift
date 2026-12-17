// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import AppKit
import SwiftUI

/// Ajustes: tela própria, fora da lista. O tema troca só a aparência.
struct SettingsScreen: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @ObservedObject var launchAtLogin: LaunchAtLoginService
    @ObservedObject var cleaningOptions: CleaningOptions
    @ObservedObject var themeManager: ThemeManager
    @ObservedObject var updater: UpdateChecker
    let onOpenDiskXRay: () -> Void
    @ObservedObject private var agents = AgentConnector.shared
    @Environment(\.popoverStyle) private var style

    var body: some View {
        VStack(spacing: 0) {
            PopoverBackBar(title: "Settings") { viewModel.screen = .home }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    PopoverSectionHeader(title: String(localized: "AI agents"))
                    agentsSection

                    if !devStack.isEmpty {
                        PopoverSectionHeader(title: String(localized: "Your dev stack"))
                        devStackSection
                    }

                    PopoverSectionHeader(title: String(localized: "Appearance"))
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                        spacing: 8
                    ) {
                        ForEach(AppTheme.allCases) { theme in
                            themeCard(theme)
                        }
                    }
                    .padding(.horizontal, 12)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Theme")

                    PopoverSectionHeader(title: String(localized: "General"))
                    VStack(spacing: 0) {
                        toggleRow(
                            "Launch at Login",
                            detail: "The icon stays in the menu bar; nothing opens in front of you.",
                            isOn: $launchAtLogin.isEnabled
                        )
                    }
                    .popoverCard(style)
                    .padding(.horizontal, 12)

                    PopoverSectionHeader(title: String(localized: "Cleaning"))
                    VStack(spacing: 0) {
                        toggleRow(
                            "Aggressive cleaning",
                            detail: "Also clears large regenerable caches (Chrome AI models, all unused Docker images)",
                            isOn: $cleaningOptions.aggressiveMode
                        )
                        Divider().overlay(style.separator)
                        toggleRow(
                            "Docker full cleanup",
                            detail: "Stops all containers and deletes every container, image and volume — databases included",
                            isOn: $cleaningOptions.dockerFullCleanup,
                            danger: true
                        )
                    }
                    .popoverCard(style)
                    .padding(.horizontal, 12)

                    ProjectFoldersSection(viewModel: viewModel)

                    PopoverSectionHeader(title: String(localized: "Updates"))
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "MAC-LIMPO \(MenuBarView.shortVersion ?? "dev")")
                                .font(.system(size: 13, weight: .semibold))
                                .textSelection(.enabled)
                            Text("Checks every hour and installs in the background")
                                .font(.system(size: 11.5))
                                .foregroundStyle(style.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 6)
                        Button("Check Now") { updater.check(manual: true) }
                            .popoverControlButton(style)
                            .disabled(MenuBarView.appVersion == nil)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .popoverCard(style)
                    .padding(.horizontal, 12)
                }
                .padding(.bottom, 12)
            }

            HStack {
                Button(action: onOpenDiskXRay) {
                    Label("Open Disk X-Ray", systemImage: "rays")
                }
                .buttonStyle(.link)
                .font(.system(size: 12))
                Spacer()
                Button(role: .destructive) {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Label("Quit MAC-LIMPO", systemImage: "power")
                        .foregroundStyle(style.danger)
                }
                .popoverControlButton(style)
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    private func themeCard(_ theme: AppTheme) -> some View {
        let on = themeManager.theme == theme
        let palette = theme.palette
        return Button {
            themeManager.theme = theme
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                ZStack(alignment: .bottomLeading) {
                    Group {
                        if palette.backgroundColors.isEmpty {
                            Rectangle()
                                .fill(theme == .classic ? Color(nsColor: .windowBackgroundColor) :
                                    Color(nsColor: .underPageBackgroundColor))
                        } else {
                            LinearGradient(colors: palette.backgroundColors, startPoint: .top, endPoint: .bottom)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Capsule().fill(palette.accentGradient).frame(width: 60, height: 5)
                        Capsule().fill(palette.secondaryText.opacity(0.5)).frame(width: 90, height: 5)
                    }
                    .padding(7)
                }
                .frame(height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                Text(theme.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .fontDesign(palette.fontDesign)
            }
            .padding(8)
            .popoverCard(style)
            .overlay {
                RoundedRectangle(cornerRadius: style.cornerRadius)
                    .strokeBorder(on ? style.accent : .clear, lineWidth: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.displayName)
        .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
    }

    // MARK: - Agentes de IA

    private var agentsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(
                // swiftlint:disable:next line_length
                "Let Claude and other AI agents check free space and clean caches and build output through MAC-LIMPO — they always ask you first. When the disk gets critical, Claude Code is warned and brings it up."
            )
            .font(.system(size: 11.5))
            .foregroundStyle(style.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            ForEach(agents.installed) { client in
                Divider().overlay(style.separator)
                agentRow(client)
            }
            Divider().overlay(style.separator)
            HStack {
                Button("Copy Configuration") { agents.copyConfiguration() }
                    .popoverControlButton(style)
                    .help("JSON for any other MCP client")
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            if let message = agents.message {
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(style.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
        .popoverCard(style)
        .padding(.horizontal, 12)
        .onAppear { agents.refresh() }
    }

    private func agentRow(_ client: AgentClient) -> some View {
        let status = agents.statuses[client] ?? .notConnected
        let busy = agents.busy.contains(client)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: client.displayName)
                    .font(.system(size: 13, weight: .semibold))
                Text(agentDetail(client, status: status))
                    .font(.system(size: 11.5))
                    .foregroundStyle(status == .connected ? style.accent : style.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if busy {
                ProgressView().controlSize(.small)
            } else if status == .connected {
                Button("Remove") { agents.disconnect(client) }
                    .popoverControlButton(style)
            } else {
                Button(status == .notConnected ? "Connect" : "Update") { agents.connect(client) }
                    .popoverControlButton(style)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func agentDetail(_ client: AgentClient, status: AgentConfig.Status) -> String {
        switch status {
        case .connected:
            client == .claudeCode && agents.claudeHooksInstalled
                ? String(localized: "Connected · warned when the disk runs low")
                : String(localized: "Connected")
        case .outdated:
            String(localized: "Points to another copy of MAC-LIMPO")
        case .notConnected:
            String(localized: "Not connected")
        }
    }

    // MARK: - Ecossistemas

    /// Ecossistemas com algo a liberar, do maior para o menor.
    private var devStack: [(ecosystem: DevEcosystem, size: Int64)] {
        DevEcosystem.allCases
            .map { ecosystem in
                (
                    ecosystem,
                    ScanResult.totalEstimatedSize(ecosystem.categories.compactMap { viewModel.scanResults[$0] })
                )
            }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
    }

    private var devStackSection: some View {
        VStack(spacing: 0) {
            ForEach(Array(devStack.enumerated()), id: \.element.ecosystem) { index, item in
                if index > 0 { Divider().overlay(style.separator) }
                HStack(spacing: 10) {
                    Image(systemName: item.ecosystem.icon)
                        .frame(width: 18)
                        .foregroundStyle(style.accent)
                    Text(verbatim: item.ecosystem.displayName)
                        .font(.system(size: 13))
                    Spacer()
                    Text(verbatim: FileSystemHelper.shared.formatBytes(item.size))
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }
        }
        .popoverCard(style)
        .padding(.horizontal, 12)
    }

    private func toggleRow(
        _ title: LocalizedStringKey,
        detail: LocalizedStringKey,
        isOn: Binding<Bool>,
        danger: Bool = false
    ) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(danger ? style.danger : style.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(danger && isOn.wrappedValue ? style.danger : style.accent)
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
    }
}
