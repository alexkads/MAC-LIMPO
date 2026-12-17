// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import SwiftUI

/// Limpando: o progresso por categoria. Ocultar volta ao Início e a limpeza
/// continua; o Início mostra a faixa "Limpando…".
struct CleaningScreen: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @Environment(\.popoverStyle) private var style

    var body: some View {
        VStack(spacing: 0) {
            PopoverBackBar(title: "Cleaning…", onBack: { viewModel.screen = .home }) {
                Button("Hide") { viewModel.screen = .home }
                    .popoverControlButton(style)
            }
            if let run = viewModel.run {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        summary(run)
                        PopoverSectionHeader(title: String(localized: "Categories"))
                        VStack(spacing: 0) {
                            ForEach(Array(run.categories.enumerated()), id: \.element) { index, category in
                                if index > 0 { Divider().overlay(style.separator) }
                                row(category, run: run)
                            }
                        }
                        .popoverCard(style)
                        .padding(.horizontal, 12)
                    }
                    .padding(.bottom, 14)
                }
            }
        }
    }

    private func summary(_ run: CleaningRun) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .lastTextBaseline) {
                Text(Bytes.text(run.freed))
                    .font(.system(size: 32, weight: .bold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .shadow(color: style.isNeon ? style.accent.opacity(0.5) : .clear, radius: style.glowRadius)
                Spacer()
                Text("of \(Bytes.text(run.estimatedTotal))")
                    .font(.system(size: 12)).foregroundStyle(style.secondary).monospacedDigit()
            }
            PopoverProgressBar(value: Double(run.results.count) / Double(max(1, run.categories.count)),
                               flowing: !run.isFinished, height: 8)
                .accessibilityElement()
                .accessibilityLabel("Cleaning")
                .accessibilityValue("\(run.results.count) of \(run.categories.count)")
            Text("\(run.results.count) of \(run.categories.count) categories done · you can close the popover, the cleanup goes on")
                .font(.system(size: 12))
                .foregroundStyle(style.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .popoverCard(style)
        .padding(.horizontal, 12)
    }

    private func row(_ category: CleaningCategory, run: CleaningRun) -> some View {
        let result = run.results[category]
        let running = run.running.contains(category)
        let status: String
        let statusColor: Color
        if let result {
            if result.errors.isEmpty {
                status = String(localized: "Done")
                statusColor = style.success
            } else {
                status = inflected("Done with ^[\(result.errors.count) errors](inflect: true)")
                statusColor = style.danger
            }
        } else if running {
            status = category.removal == .trash ? String(localized: "Moving to the Trash…") : String(localized: "Deleting…")
            statusColor = style.secondary
        } else {
            status = String(localized: "Queued")
            statusColor = style.tertiary
        }
        return HStack(spacing: 11) {
            CategoryTile(category: category, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(category.displayName).font(.system(size: 13, weight: .semibold))
                Text(status).font(.system(size: 11.5)).foregroundStyle(statusColor)
            }
            Spacer(minLength: 6)
            Text(Bytes.text(result?.bytesRemoved ?? run.estimates[category] ?? 0))
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(result == nil ? style.tertiary : style.text)
            Group {
                if result != nil {
                    Image(systemName: result?.errors.isEmpty == false ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(statusColor)
                } else if running {
                    PopoverSpinner()
                } else {
                    Image(systemName: "clock").foregroundStyle(style.tertiary)
                }
            }
            .frame(width: 18)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}
