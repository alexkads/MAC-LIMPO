// SPDX-License-Identifier: GPL-3.0-or-later
// MAC-LIMPO — Copyright (C) 2025-2026 Alex S S Fonseca and contributors.

import Foundation

/// Jobs prontos que vêm com o app (galeria "Prontos para usar"). Os três
/// primeiros eram categorias fixas: quem os usava recebe o job ativo, com o
/// nome antigo como apelido no MCP.
enum JobTemplates {
    struct Template: Sendable {
        let job: CleaningJob
        /// O que o job leva, em uma linha (mostrado na galeria).
        let summary: String
        /// Grupo na galeria.
        let group: String
        /// Nome da categoria que ele substitui, se substitui.
        let migratedCategory: String?
    }

    static var all: [Template] {
        [tiktok, agentLeftovers, azure, obsReplays, unityCache, figmaFonts, steamShaders]
    }

    static func template(id: String) -> Template? {
        all.first { $0.job.id == id }
    }

    private static let byTemplate = CleaningJob.Origin(by: "template")

    /// Cache de navegador, arquivos temporários e logs. Effects, overlays,
    /// imagens e Local Storage são criações da pessoa e ficam.
    static let tiktok: Template = {
        let base = "~/Library/Application Support/TikTok LIVE Studio"
        return Template(
            job: CleaningJob(
                id: "tiktok-live-studio", name: "TikTok LIVE Studio",
                aliases: ["tiktokLiveStudio", "TikTok LIVE Studio"],
                locations: ["gecko_cache", "fileCache", "logs"].map { .init(path: "\(base)/\($0)") },
                rules: .init(skipIfAppRunning: ["com.bytedance.TikTokLIVEStudio"]),
                access: .init(agentsRunWithoutAsking: true), origin: byTemplate
            ),
            summary: String(localized: "Browser cache, file cache and logs; keeps your effects and assets"),
            group: String(localized: "Apps"), migratedCategory: "TikTok LIVE Studio"
        )
    }()

    /// Sobras de agentes e de testes que nenhum cache cobre. Tudo é recriado
    /// pela própria ferramenta; o que mudou há pouco e a versão em uso ficam.
    static let agentLeftovers = Template(
        job: CleaningJob(
            id: "agent-test-leftovers", name: "Agent & test leftovers",
            aliases: ["agentRuns", "AI Agents & Test Runs"],
            locations: [
                .init(path: "~/.maestro/tests"),
                .init(path: "~/Library/Application Support/Claude/simulator-builds"),
                .init(path: "~/.claude/projects/*/*/tool-results", select: .itself),
                .init(path: "~/.codex/packages/*/releases"),
                .init(path: "~/Library/Developer/Xcode/CodingAssistant/Agents/*")
            ],
            rules: .init(olderThanDays: 7, keepNewest: 1),
            access: .init(agentsRunWithoutAsking: true), origin: byTemplate
        ),
        summary: String(localized: "Old test runs, simulator builds, tool outputs and replaced agent versions (keeps the newest)"),
        group: String(localized: "Development"), migratedCategory: "AI Agents & Test Runs"
    )

    /// Azure Functions Core Tools baixados pelo plugin do IntelliJ, pacotes de
    /// extensão do próprio Core Tools e versões antigas da extensão do VS Code.
    static let azure = Template(
        job: CleaningJob(
            id: "azure-functions-core-tools", name: "Azure Functions Core Tools",
            aliases: ["azureTools", "Azure Tools"],
            locations: [
                .init(path: "~/.AzureToolsForIntelliJ/AzureFunctionsCoreTools"),
                .init(path: "~/.azure-functions-core-tools/Functions/ExtensionBundles/*"),
                .init(path: "~/.vscode/extensions", match: ["ms-azuretools.vscode-azurefunctions-*"])
            ],
            rules: .init(keepNewest: 1),
            access: .init(agentsRunWithoutAsking: true), origin: byTemplate
        ),
        summary: String(localized: "Core Tools downloaded by IntelliJ, old extension bundles and VS Code extension versions"),
        group: String(localized: "Development"), migratedCategory: "Azure Tools"
    )

    static let obsReplays = Template(
        job: CleaningJob(
            id: "obs-replays", name: "OBS replays",
            locations: [.init(path: "~/Movies", select: .files, match: ["Replay *.mkv", "Replay *.mp4"])],
            rules: .init(olderThanDays: 14, skipIfAppRunning: ["com.obsproject.obs-studio"]),
            origin: byTemplate
        ),
        summary: String(localized: "Replay buffer recordings older than 14 days"),
        group: String(localized: "Media"), migratedCategory: nil
    )

    static let unityCache = Template(
        job: CleaningJob(
            id: "unity-cache", name: "Unity caches",
            locations: [
                .init(path: "~/Library/Unity/cache"),
                .init(path: "~/Library/Caches/com.unity3d.UnityEditor")
            ],
            rules: .init(skipIfAppRunning: ["com.unity3d.UnityEditor5.x"]),
            origin: byTemplate
        ),
        summary: String(localized: "Downloaded packages and editor caches; Unity downloads them again"),
        group: String(localized: "Development"), migratedCategory: nil
    )

    static let figmaFonts = Template(
        job: CleaningJob(
            id: "figma-cache", name: "Figma cache",
            locations: [.init(path: "~/Library/Application Support/Figma/DesktopProfile/v2/Cache")],
            rules: .init(skipIfAppRunning: ["com.figma.Desktop"]),
            origin: byTemplate
        ),
        summary: String(localized: "Figma's web cache; your files live in the cloud"),
        group: String(localized: "Apps"), migratedCategory: nil
    )

    static let steamShaders = Template(
        job: CleaningJob(
            id: "steam-shader-cache", name: "Steam shader cache",
            locations: [.init(path: "~/Library/Application Support/Steam/steamapps/shadercache")],
            rules: .init(skipIfAppRunning: ["com.valvesoftware.steam"]),
            origin: byTemplate
        ),
        summary: String(localized: "Compiled shaders; games build them again"),
        group: String(localized: "Games"), migratedCategory: nil
    )
}
