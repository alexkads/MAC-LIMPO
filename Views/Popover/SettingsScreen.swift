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
    @Environment(\.popoverStyle) private var style

    var body: some View {
        VStack(spacing: 0) {
            PopoverBackBar(title: "Settings") { viewModel.screen = .home }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    PopoverSectionHeader(title: String(localized: "Appearance"))
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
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
                            Rectangle().fill(theme == .classic ? Color(nsColor: .windowBackgroundColor) : Color(nsColor: .underPageBackgroundColor))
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

    private func toggleRow(_ title: LocalizedStringKey, detail: LocalizedStringKey, isOn: Binding<Bool>, danger: Bool = false) -> some View {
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
