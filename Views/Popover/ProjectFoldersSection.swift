// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import AppKit
import Combine
import SwiftUI

/// Estado da seção "Pastas de projeto": a descoberta lê arquivos de vários
/// apps, então roda fora da MainActor e só o resultado volta para a tela.
@MainActor
final class ProjectFoldersModel: ObservableObject {
    @Published private(set) var roots: [ProjectRoots.Root] = []
    @Published private(set) var loading = false
    @Published var refusal: String?

    /// Categorias que leem as pastas de projeto: voltam a medir após um ajuste.
    static let affectedCategories: [CleaningCategory] = [.development, .rustTargets, .dotnetSdks]

    func reload() {
        loading = true
        Task.detached(priority: .utility) {
            let roots = ProjectRoots().roots()
            await MainActor.run {
                self.roots = roots
                self.loading = false
            }
        }
    }

    func add(_ url: URL) -> Bool {
        if let refusal = ProjectRoots().add(url.path) {
            self.refusal = refusal.message
            return false
        }
        refusal = nil
        reload()
        return true
    }

    func remove(_ root: ProjectRoots.Root) {
        ProjectRoots().remove(root.path)
        refusal = nil
        reload()
    }
}

struct ProjectFoldersSection: View {
    @ObservedObject var viewModel: MenuBarViewModel
    @StateObject private var model = ProjectFoldersModel()
    @Environment(\.popoverStyle) private var style

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PopoverSectionHeader(title: String(localized: "Project Folders"))
            VStack(alignment: .leading, spacing: 0) {
                Text("Project Builds, Rust Targets and .NET look for build output here. Found from common folders and the projects Xcode, VS Code and JetBrains IDEs opened.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(style.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                if model.roots.isEmpty, !model.loading {
                    Text("No project folders found. Add the folder where your code lives.")
                        .font(.system(size: 12))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                ForEach(model.roots) { root in
                    Divider().overlay(style.separator)
                    row(root)
                }

                if let refusal = model.refusal {
                    Divider().overlay(style.separator)
                    Label(refusal, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(style.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }

                Divider().overlay(style.separator)
                HStack {
                    Button("Add Folder…", action: chooseFolder)
                        .popoverControlButton(style)
                    Spacer()
                    if model.loading { ProgressView().controlSize(.small) }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
            .popoverCard(style)
            .padding(.horizontal, 12)
        }
        .onAppear { model.reload() }
    }

    private func row(_ root: ProjectRoots.Root) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .foregroundStyle(style.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: (root.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(root.path)
                Text(root.source.displayName)
                    .font(.system(size: 10.5))
                    .foregroundStyle(style.secondary)
            }
            Spacer(minLength: 4)
            Button {
                model.remove(root)
                rescan()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.borderless)
            .help(String(localized: "Remove from project folders"))
            .accessibilityLabel(String(localized: "Remove \((root.path as NSString).lastPathComponent)"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Choose a folder where your projects live")
        NSApp.activate()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            if model.add(url) { rescan() }
        }
    }

    private func rescan() {
        for category in ProjectFoldersModel.affectedCategories {
            viewModel.scanCategory(category)
        }
    }
}
