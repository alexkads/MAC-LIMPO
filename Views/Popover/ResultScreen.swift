// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import AppKit
import SwiftUI

/// Resultado: quanto saiu, o que ainda está no Lixo (é ao esvaziar que o
/// espaço volta) e o que deu erro, com o motivo e "Tentar de novo".
struct ResultScreen: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @Environment(\.popoverStyle) private var style

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: "MAC-LIMPO")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(style.titleFill)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)

            if let run = viewModel.run {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        summary(run)
                        trash(run)
                        PopoverSectionHeader(
                            title: String(localized: "By category"),
                            trailing: inflected("^[\(run.filesRemoved) files](inflect: true) · \(Duration.seconds(run.duration).formatted(.units(allowed: [.minutes, .seconds], width: .narrow)))")
                        )
                        VStack(spacing: 0) {
                            ForEach(Array(run.categories.enumerated()), id: \.element) { index, category in
                                if index > 0 { Divider().overlay(style.separator) }
                                row(category, result: run.results[category])
                            }
                        }
                        .popoverCard(style)
                        .padding(.horizontal, 12)
                        ForEach(run.failures, id: \.category) { failure in
                            failureCallout(failure)
                        }
                    }
                    .padding(.bottom, 12)
                }
            }

            Button(action: viewModel.finishResult) {
                Text("Done").frame(maxWidth: .infinity)
            }
            .popoverPrimaryButton(style)
            .keyboardShortcut(.defaultAction)
            .padding(12)
        }
    }

    private func summary(_ run: CleaningRun) -> some View {
        let ok = run.failures.isEmpty
        return VStack(spacing: 6) {
            Image(systemName: ok ? "checkmark" : "exclamationmark")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(ok ? style.success : style.warning)
                .frame(width: 46, height: 46)
                .background((ok ? style.success : style.warning).opacity(0.16), in: Circle())
                .accessibilityHidden(true)
            Text(Bytes.text(run.freed))
                .font(.system(size: 32, weight: .bold))
                .monospacedDigit()
                .shadow(color: style.isNeon ? style.accent.opacity(0.5) : .clear, radius: style.glowRadius)
            Text("cleaned · the disk has \(Bytes.text(viewModel.freeDiskSpace)) free")
                .font(.system(size: 13))
                .foregroundStyle(style.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .padding(.horizontal, 16)
        .popoverCard(style)
        .padding(.horizontal, 12)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func trash(_ run: CleaningRun) -> some View {
        let inTrash = max(viewModel.size(of: .trash), run.movedToTrash)
        if inTrash > 0, !run.categories.contains(.trash) {
            PopoverCallout(icon: "trash.fill", tint: style.warning) {
                Text("\(Bytes.text(inTrash)) is in the Trash")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(style.warning)
                Text("\(Bytes.text(run.movedToTrash)) from this cleanup can still be restored. The space only comes back when the Trash is emptied.")
                    .font(.system(size: 12))
                    .foregroundStyle(style.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(action: viewModel.reviewEmptyTrash) {
                        Text("Empty Trash · \(Bytes.text(inTrash))").frame(maxWidth: .infinity)
                    }
                    .popoverPrimaryButton(style)
                    Button("Open") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash"))
                    }
                    .popoverControlButton(style)
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
        }
    }

    private func row(_ category: CleaningCategory, result: CleaningResult?) -> some View {
        let failed = !(result?.errors.isEmpty ?? true)
        let note: String
        let noteColor: Color
        if failed {
            note = inflected("^[\(result?.errors.count ?? 0) items](inflect: true) stayed")
            noteColor = style.danger
        } else if category.removal == .trash {
            note = String(localized: "In the Trash")
            noteColor = style.secondary
        } else {
            note = String(localized: "Deleted for good")
            noteColor = style.warning
        }
        return HStack(spacing: 11) {
            CategoryTile(category: category, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(category.displayName).font(.system(size: 13, weight: .semibold))
                Text(note).font(.system(size: 11.5)).foregroundStyle(noteColor)
            }
            Spacer(minLength: 6)
            Text(Bytes.text(result?.bytesRemoved ?? 0))
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func failureCallout(_ result: CleaningResult) -> some View {
        PopoverCallout(icon: "exclamationmark.triangle.fill", tint: style.danger) {
            Text("\(result.category.displayName): ^[\(result.errors.count) items](inflect: true) stayed")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(style.danger)
            ForEach(Array(result.errors.prefix(2).enumerated()), id: \.offset) { _, error in
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(style.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            if result.errors.count > 2 {
                Text("and ^[\(result.errors.count - 2) more](inflect: true)")
                    .font(.system(size: 11.5)).foregroundStyle(style.tertiary)
            }
            Button("Try Again") { viewModel.retry(result.category) }
                .popoverControlButton(style)
                .controlSize(.small)
                .padding(.top, 2)
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
    }
}
