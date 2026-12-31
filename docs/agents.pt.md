# Agentes de IA (MCP)

O MAC-LIMPO conversa com agentes de IA pelo **Model Context Protocol (MCP)**. Conecte uma vez e o Claude Desktop, o Claude Code, o Cursor, o VS Code, o Windsurf ou qualquer outro cliente MCP passam a ver o espaço livre, quanto as ferramentas de Node.js, .NET, Swift, Kotlin, Flutter e Rust estão ocupando, e limpar caches e builds — sempre perguntando antes.

## Quando o disco fica crítico

É para isso que a integração existe: você não precisa perceber que o disco encheu.

- **O Claude Code é avisado.** Ao conectar o Claude Code, o MAC-LIMPO acrescenta dois hooks pequenos ao `~/.claude/settings.json`. Quando uma sessão começa com menos de **40 GB** livres, ou você manda uma mensagem com menos de **15 GB** (no máximo a cada 30 minutos), o Claude recebe um aviso no contexto e puxa o assunto: quanto sobra, o que dá para limpar no projeto atual e o que ele sugere.
- **O MAC-LIMPO notifica.** Com o app aberto, ele confere o disco a cada 5 minutos e manda uma notificação quando fica crítico — sugerindo pedir ao Claude, se houver agente conectado.
- **Um build falhou com `No space left on device`?** O agente chama `disk_status` e segue dali.

## Conectar

Abra o MAC-LIMPO na barra de menus → **Ajustes** → **Agentes de IA** e clique em **Conectar** ao lado de cada cliente instalado:

| Cliente | O que o MAC-LIMPO muda |
|---|---|
| Claude Desktop | Adiciona `mac-limpo` ao `~/Library/Application Support/Claude/claude_desktop_config.json` (seus outros servidores e preferências ficam). Reabra o Claude. |
| Claude Code | Roda `claude mcp add --scope user mac-limpo …` e acrescenta os hooks do aviso de disco. As sessões novas ganham as ferramentas. |
| Cursor | `~/.cursor/mcp.json` |
| VS Code | `~/Library/Application Support/Code/User/mcp.json` |
| Windsurf | `~/.codeium/windsurf/mcp_config.json` |

Na primeira vez que um arquivo muda, o original fica salvo ao lado como `<arquivo>.mac-limpo-backup`. Arquivo com comentários (JSONC) nunca é reescrito: use **Copiar Configuração** e cole à mão. **Remover** tira o MAC-LIMPO de novo (e os hooks, no Claude Code).

Outro cliente qualquer: o servidor é o próprio app com `--mcp`.

```json
{
  "mcpServers": {
    "mac-limpo": {
      "command": "/Applications/MAC-LIMPO.app/Contents/MacOS/MAC-LIMPO",
      "args": ["--mcp"]
    }
  }
}
```

Ele roda junto com o app da barra de menus e sai quando o cliente fecha.

**Atualizar o MAC-LIMPO não o interrompe.** O instalador deixa os servidores MCP rodando, e cada um troca a si mesmo pela versão nova assim que fica ocioso: o cliente recebe o aviso `tools/list_changed` e a resposta seguinte diz para qual versão ele passou. (Servidores da 1.3.42 ou anteriores seguem funcionando com as ferramentas antigas até o cliente reiniciar.)

## Ferramentas

| Ferramenta | O que faz | Apaga? |
|---|---|---|
| `disk_status` | Espaço livre e total e um nível: ok, baixo (< 40 GB) ou crítico (< 15 GB), com a orientação | Não |
| `dev_environment` | Quais ecossistemas estão instalados (Node.js, .NET, Swift & Xcode, Kotlin & Android, Flutter & Dart, Rust), versões e quanto os caches de cada um ocupam | Não |
| `list_categories` | Todas as categorias com id, grupo, ecossistema e se vão para o Lixo | Não |
| `scan` | Quanto cada categoria (ou um grupo) liberaria | Não |
| `project_artifacts` | Saídas de build de uma pasta de projeto: `node_modules`, `.next`, `.turbo`, `.angular`, `bin/obj`, `.build`, `build`, `.gradle`, `.kotlin`, `.dart_tool`, `dist` | Não |
| `clean_project` | Manda esses artefatos para o Lixo | Sim — para o Lixo |
| `clean` | Limpa as categorias que nomear | Sim |
| `jobs_list` / `templates_list` | Seus jobs de limpeza e os prontos | Não |
| `job_preview` | O que um job (ou rascunho) tiraria agora, e o que fica e por quê | Não |
| `job_propose` | Propõe um job — ele espera a sua aprovação no menu | Não |
| `job_run` | Roda um job — pergunta no menu, a menos que você tenha liberado agentes para ele | Sim |
| `job_history` | Últimas execuções de um job, ou a resposta a um `job_run` pendente | Não |

### Chamadas demoradas

A maioria dos clientes desiste de uma chamada depois de um minuto, então nada aqui espera mais de 45 segundos:

- `scan` e `dev_environment` respondem com o que ficou pronto; as categorias que ainda estão medindo vêm em `still_measuring` e seguem em segundo plano. Chame `scan` de novo com elas para pegar o resto.
- `clean` responde `status: "running"` com o que já terminou. Chame de novo com as mesmas categorias: ele retoma essa limpeza e nunca começa outra.
- `job_run` espera 40 segundos pela sua resposta no menu, por padrão, e depois devolve `pending` com um `request_id`.

As chamadas são atendidas em paralelo (limpezas, uma por vez), o cliente que manda `progressToken` recebe avisos de andamento, e um pedido cancelado é descartado. Depois que um agente limpa algo, o MAC-LIMPO aberto mede essas categorias de novo.

## Jobs

Limpezas específicas do seu Mac são **jobs**. Um agente pode descrever um — "traces do Playwright em `~/Developer/*/test-results`, só ao lado de `playwright.config.ts`" —, testá-lo com `job_preview` e propô-lo com `job_propose`. Nada roda e nenhum job existe até você aprovar a proposta no menu, que mostra o motivo como texto do agente e destaca o que sai de vez ou roda como comando. Depois, `job_run` pergunta no menu (e por notificação) e espera a sua resposta, a menos que você tenha marcado **Agentes podem rodar sem perguntar** naquele job. Um agente nunca se dá essa permissão. Os nomes das categorias antigas (`TikTok LIVE Studio`, `Azure Tools`, `AI Agents & Test Runs`) continuam valendo em `scan` e `clean`.

## Segurança

- As ferramentas de limpeza são marcadas como *destrutivas*: o cliente pede a sua aprovação antes de cada chamada.
- Não existe "limpar tudo": `clean` exige as categorias pelo nome. Esvaziar o Lixo, remover emuladores do Android, zerar simuladores do iOS e a limpeza total do Docker não estão disponíveis para agentes.
- `clean_project` só leva pastas provadas pelo manifesto do ecossistema (`node_modules` ao lado de `package.json`, `.dart_tool` ao lado de `pubspec.yaml`, `.gradle` ao lado de `settings.gradle`…), só dentro da sua pasta pessoal, e pula projetos que um processo está usando — servidor de desenvolvimento, daemon do Gradle, analisador do Dart. O próprio agente não conta.
- As pastas `target/` do Rust ficam fora do `clean_project`: o agente roda `cargo clean` ou limpa a categoria *Rust Targets*.
- O cliente abre o servidor com as permissões dele: sem Acesso Total ao Disco para o cliente, as categorias em pastas protegidas são puladas em vez de pedir permissão.

## Pelo Terminal

```bash
/Applications/MAC-LIMPO.app/Contents/MacOS/MAC-LIMPO --disk-status
```

Mostra o estado do disco em JSON. Com `--hook=session` ou `--hook=prompt`, imprime só o texto do aviso (ou nada), que é o que os hooks do Claude Code usam.
