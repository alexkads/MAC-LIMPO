# AI agents (MCP)

MAC-LIMPO talks to AI agents through the **Model Context Protocol (MCP)**. Connect it once and Claude Desktop, Claude Code, Cursor, VS Code, Windsurf or any other MCP client can check free space, see what your Node.js, .NET, Swift, Kotlin, Flutter and Rust tooling is taking, and clean caches and build output — always asking you first.

## When the disk gets critical

This is the point of the integration: you don't have to notice the disk is full.

- **Claude Code is warned.** Connecting Claude Code also adds two small hooks to `~/.claude/settings.json`. When a session starts with less than **40 GB** free, or you send a message with less than **15 GB** free (at most once every 30 minutes), Claude gets a note in its context and brings the subject up itself: how much is free, what it can clean in the current project, and what it suggests.
- **MAC-LIMPO notifies you.** With the app open, it checks the disk every 5 minutes and sends a notification when it gets critical — suggesting you ask Claude if an agent is connected.
- **A build fails with `No space left on device`?** The agent calls `disk_status` and goes from there.

## Connect

Open MAC-LIMPO from the menu bar → **Settings** → **AI agents** and click **Connect** next to each installed client:

| Client | What MAC-LIMPO changes |
|---|---|
| Claude Desktop | Adds `mac-limpo` to `~/Library/Application Support/Claude/claude_desktop_config.json` (your other servers and preferences stay). Restart Claude. |
| Claude Code | Runs `claude mcp add --scope user mac-limpo …` and adds the disk-warning hooks. New sessions get the tools. |
| Cursor | `~/.cursor/mcp.json` |
| VS Code | `~/Library/Application Support/Code/User/mcp.json` |
| Windsurf | `~/.codeium/windsurf/mcp_config.json` |

The first time a file is changed, the original is saved next to it as `<file>.mac-limpo-backup`. A file with comments (JSONC) is never rewritten: use **Copy Configuration** and paste it in by hand. **Remove** takes MAC-LIMPO out again (and the hooks, for Claude Code).

Any other client: the server is the app itself with `--mcp`.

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

It runs alongside the menu-bar app and exits when the client closes.

**Updating MAC-LIMPO doesn't interrupt it.** The installer leaves the MCP servers running, and each one reloads itself into the new version as soon as it is idle: the client gets a `tools/list_changed` notification and the next answer says which version it moved to. (Servers from 1.3.42 or older keep working with the old tools until the client restarts.)

## Tools

| Tool | What it does | Deletes? |
|---|---|---|
| `disk_status` | Free and total space and a level: ok, low (< 40 GB) or critical (< 15 GB), with advice | No |
| `dev_environment` | Which ecosystems are installed (Node.js, .NET, Swift & Xcode, Kotlin & Android, Flutter & Dart, Rust), tool versions and how much each one's caches take | No |
| `list_categories` | Every cleaning category with its id, group, ecosystem and whether it goes to the Trash | No |
| `scan` | How much each category (or a group) would free | No |
| `project_artifacts` | Build output inside one project folder: `node_modules`, `.next`, `.turbo`, `.angular`, `bin/obj`, `.build`, `build`, `.gradle`, `.kotlin`, `.dart_tool`, `dist` | No |
| `clean_project` | Moves those artifacts to the Trash | Yes — to the Trash |
| `clean` | Cleans the categories it names | Yes |
| `jobs_list` / `templates_list` | Your cleanup jobs and the ready-made ones | No |
| `job_preview` | What a job (or a draft) would remove now, and what stays and why | No |
| `job_propose` | Proposes a job — it waits for your approval in the menu | No |
| `job_run` | Runs a job — asks you in the menu unless you allowed agents for it | Yes |
| `job_history` | A job's recent runs, or the answer to a pending `job_run` | No |

### Long calls

Most clients give up on a call after about a minute, so nothing here waits longer than 45 seconds:

- `scan` and `dev_environment` answer with what is ready; the categories still being measured come in `still_measuring` and keep going in the background. Call `scan` again with them to get the rest.
- `clean` answers `status: "running"` with what is done. Call it again with the same categories: it resumes that cleanup and never starts a second one.
- `job_run` waits 40 seconds for your answer in the menu by default, then returns `pending` with a `request_id`.

Calls are served in parallel (cleanups one at a time), a client that sends a `progressToken` gets progress notifications, and a cancelled request is dropped. After an agent cleans something, the open MAC-LIMPO measures those categories again.

## Jobs

Cleanups specific to your Mac are **jobs** ([Cleaning › Jobs](cleaning.md#jobs)). An agent can describe one — "Playwright traces under `~/Developer/*/test-results`, only next to `playwright.config.ts`" — try it with `job_preview` and propose it with `job_propose`. Nothing runs and no job exists until you approve the proposal in the menu, where its reason is shown as the agent's words and anything deleted for good or run as a command stands out. `job_run` then asks you in the menu (and by notification) and waits for your answer, unless you ticked **Agents can run without asking** for that job. An agent can never give itself that permission. Names of the old categories (`TikTok LIVE Studio`, `Azure Tools`, `AI Agents & Test Runs`) still work in `scan` and `clean`.

## Safety

- The cleaning tools are marked *destructive*, so the client asks for your approval before each call.
- There is no "clean everything": `clean` needs the categories by name. Emptying the Trash, removing Android emulators, erasing iOS simulators and Docker full cleanup aren't available to agents.
- `clean_project` only takes folders proven by the ecosystem's manifest (`node_modules` next to `package.json`, `.dart_tool` next to `pubspec.yaml`, `.gradle` next to `settings.gradle`…), only inside your home folder, and skips projects a process is using — a dev server, the Gradle daemon, the Dart analyzer. The agent itself doesn't count.
- Rust `target/` folders aren't part of `clean_project`: the agent runs `cargo clean`, or cleans the *Rust Targets* category.
- Clients launch the server under their own permissions: without Full Disk Access for the client, categories in protected folders are skipped instead of prompting.

## From the terminal

```bash
/Applications/MAC-LIMPO.app/Contents/MacOS/MAC-LIMPO --disk-status
```

Prints the disk state as JSON. With `--hook=session` or `--hook=prompt` it prints only the warning text (or nothing), which is what the Claude Code hooks use.
