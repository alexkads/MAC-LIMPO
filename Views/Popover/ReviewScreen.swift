// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import SwiftUI

/// Revisar: substitui a confirmação. Separa o que sai de vez do que vai para o
/// Lixo, com caixas para tirar categorias e o total que se atualiza.
struct ReviewScreen: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @ObservedObject var cleaningOptions: CleaningOptions
    @Environment(\.popoverStyle) private var style

    var body: some View {
        let candidates = viewModel.reviewCandidates
        let selected = candidates.filter(viewModel.reviewSelection.contains)
        let permanent = candidates.filter { $0.removal == .permanent }
        let trash = candidates.filter { $0.removal == .trash }
        let total = viewModel.total(of: selected)
        let toTrash = viewModel.total(of: selected.filter { $0.removal == .trash })
        let dockerWipe = cleaningOptions.dockerFullCleanup && selected.contains(.docker)
        let itemChoice = selected.contains(where: \.requiresItemChoice)
        let alwaysReviews = selected.contains(.trash) || dockerWipe || itemChoice

        VStack(spacing: 0) {
            PopoverBackBar(title: "Review cleanup") { viewModel.screen = .home }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Will free")
                            .font(.system(size: 11, weight: .semibold))
                            .textCase(.uppercase)
                            .tracking(0.6)
                            .foregroundStyle(style.secondary)
                        Text(Bytes.text(total))
                            .font(.system(size: 32, weight: .bold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .shadow(color: style.isNeon ? style.accent.opacity(0.5) : .clear, radius: style.glowRadius)
                        Text("\(selected.count) of \(candidates.count) selected")
                            .font(.system(size: 12))
                            .foregroundStyle(style.secondary)
                            .monospacedDigit()
                        if toTrash > 0 {
                            Text("\(Bytes.text(toTrash)) goes to the Trash: the space comes back when you empty it.")
                                .font(.system(size: 12))
                                .foregroundStyle(style.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .popoverCard(style)
                    .padding(.horizontal, 12)
                    .accessibilityElement(children: .combine)

                    if dockerWipe {
                        PopoverCallout(icon: "exclamationmark.octagon.fill", tint: style.danger) {
                            Text("Docker full cleanup is on").font(.system(size: 13, weight: .bold)).foregroundStyle(style.danger)
                            Text("All containers are stopped and removed, along with all images and volumes — databases included.")
                                .font(.system(size: 12))
                                .foregroundStyle(style.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                    }

                    let aggressive = cleaningOptions.aggressiveMode ? CleaningCategory.aggressiveNotes(for: selected) : []
                    if !aggressive.isEmpty {
                        PopoverCallout(icon: "bolt.fill", tint: style.warning) {
                            Text("Aggressive mode is on").font(.system(size: 13, weight: .bold)).foregroundStyle(style.warning)
                            ForEach(aggressive, id: \.self) { note in
                                Text(note)
                                    .font(.system(size: 12))
                                    .foregroundStyle(style.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                    }

                    if itemChoice {
                        PopoverCallout(icon: "exclamationmark.triangle.fill", tint: style.warning) {
                            ForEach(selected.compactMap(\.choiceWarning), id: \.self) { warning in
                                Text(warning)
                                    .font(.system(size: 12))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                    }

                    if !permanent.isEmpty {
                        group(
                            title: String(localized: "Deleted for good"),
                            icon: "exclamationmark.triangle.fill",
                            tint: style.warning,
                            categories: permanent,
                            note: String(localized: "Can't be restored. Caches and builds are recreated when the apps and projects need them.")
                        )
                    }
                    if !trash.isEmpty {
                        group(
                            title: String(localized: "Goes to the Trash"),
                            icon: "trash",
                            tint: style.secondary,
                            categories: trash,
                            note: String(localized: "Can be restored from the Trash. The space only comes back when it's emptied.")
                        )
                    }

                    if !alwaysReviews {
                        Toggle(isOn: $viewModel.skipReview) {
                            Text("Don't review again until the app quits")
                                .font(.system(size: 12))
                                .foregroundStyle(style.secondary)
                        }
                        .toggleStyle(.checkbox)
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                    }
                }
                .padding(.bottom, 12)
            }

            HStack(spacing: 8) {
                Button {
                    viewModel.screen = .home
                } label: {
                    Text("Cancel").frame(minWidth: 70, minHeight: style.isGlass ? nil : 34)
                }
                .popoverControlButton(style)
                .controlSize(.large)
                .fixedSize()

                Button(action: viewModel.confirmReview) {
                    Text(selected.isEmpty ? String(localized: "Select something to clean") : String(localized: "Clean \(Bytes.text(total))"))
                        .frame(maxWidth: .infinity)
                }
                .popoverPrimaryButton(style)
                .disabled(selected.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
        }
    }

    private func group(title: String, icon: String, tint: Color, categories: [CleaningCategory], note: String) -> some View {
        let selectedTotal = viewModel.total(of: categories.filter(viewModel.reviewSelection.contains))
        return VStack(alignment: .leading, spacing: 0) {
            PopoverSectionHeader(title: title, trailing: Bytes.text(selectedTotal), tint: tint, icon: icon)
            VStack(spacing: 0) {
                ForEach(Array(categories.enumerated()), id: \.element) { index, category in
                    if index > 0 { Divider().overlay(style.separator) }
                    row(category)
                }
            }
            .popoverCard(style)
            .padding(.horizontal, 12)
            Text(note)
                .font(.system(size: 11.5))
                .foregroundStyle(style.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.top, 6)
        }
    }

    private func row(_ category: CleaningCategory) -> some View {
        let on = viewModel.reviewSelection.contains(category)
        let result = viewModel.reviewed(category)
        let detail = category.requiresItemChoice ? (result?.items ?? []).joined(separator: ", ") : (result?.pathSizes.count ?? 0) > 0
            ? inflected("^[\(result?.pathSizes.count ?? 0) folders](inflect: true)")
            : category.description
        return Button {
            viewModel.toggleReview(category)
        } label: {
            HStack(spacing: 11) {
                PopoverCheckbox(isOn: on)
                CategoryTile(category: category, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(category.displayName).font(.system(size: 13, weight: .semibold))
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(style.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(Bytes.text(result?.estimatedSize ?? 0))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .opacity(on ? 1 : 0.55)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint("Selects or deselects this category")
    }
}
