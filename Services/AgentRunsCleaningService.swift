import Foundation

/// Sobras de agentes de IA e de execuções de teste que nenhum cache cobre:
/// saída dos testes do Maestro (um `device-simulator.log` de ~135 MB por
/// execução), builds de simulador do app Claude, anexos de ferramenta das
/// sessões antigas do Claude Code e versões substituídas dos agentes do Codex
/// e do Coding Assistant do Xcode. Tudo é recriado pela própria ferramenta;
/// a versão em uso e o que foi mexido há pouco ficam.
final class AgentRunsCleaningService: PathBasedCleaningService, @unchecked Sendable {
    init() {
        super.init(category: .agentRuns, targets: [
            CleanTarget("~/.maestro/tests", label: "Maestro test runs", strategy: .removeContents, olderThanDays: 7),
            CleanTarget(
                "~/Library/Application Support/Claude/simulator-builds",
                label: "Claude simulator builds",
                strategy: .removeContents,
                olderThanDays: 7
            ),
            // Saídas grandes de ferramentas que o Claude Code guarda ao lado da
            // transcrição; a transcrição (`<sessão>.jsonl`) e a memória ficam.
            CleanTarget("~/.claude/projects/*/*/tool-results", label: "Claude Code tool results", olderThanDays: 30),
            // `current -> releases/<versão>` é preservado mesmo se não for a mais nova.
            CleanTarget(
                "~/.codex/packages/*/releases",
                label: "Codex old releases",
                strategy: .removeContents,
                keepNewest: 1
            ),
            CleanTarget(
                "~/Library/Developer/Xcode/CodingAssistant/Agents/*",
                label: "Xcode Coding Assistant old agents",
                strategy: .removeContents,
                keepNewest: 1
            )
        ])
    }
}
