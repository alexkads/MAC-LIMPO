# Cleaning categories

MAC-LIMPO ships **50 cleaning categories**. Each one is scanned first — the popover shows how much it would free — and only cleaned when you click it (or *Clean All*), after a confirmation.

!!! tip "Aggressive mode"
    Some categories hold back large caches that are expensive to rebuild (local AI models, all unused Docker images, old simulator runtimes, Time Machine local snapshots). Turn on **Aggressive cleaning** in the popover settings to include them.

## Development

| Category | What it cleans |
|---|---|
| **.NET SDKs** | Remove superseded .NET SDK and runtime patches (keeps newest of each line; asks admin password) |
| **AI Models** | Remove local AI model caches (Ollama/LM Studio models need aggressive mode) |
| **AI Tools** | Clear AI tools cache (Claude, Gemini, Cursor, Copilot) |
| **Android Emulators** | Android emulators with their apps, accounts and data: you choose which ones go to the Trash (never part of Clean All) |
| **Android SDK** | Remove system images no emulator uses and old NDKs no project asks for (permanent removal) |
| **API Tools** | Clean Postman, Insomnia, Bruno caches and logs |
| **Bun Cache** | Clear Bun's global install cache |
| **Cargo Build Cache** | Cargo's shared build cache in `~/.cargo/build`, rebuilt on the next build (permanent removal) |
| **Cargo/Rust** | Clean Rust/Cargo build cache and registry |
| **Cypress** | Clean Cypress test data and browser binary cache |
| **Dart Analysis** | Dart analysis server cache used by Flutter and Dart editors (rebuilt when a project opens) |
| **Dev Packages** | Clear npm, pip, brew, and cargo caches |
| **Docker** | Remove unused images, build cache and unused cache volumes (stopped containers stay) |
| **Expo Cache** | Clear Expo Go, APK, and simulator app caches |
| **Go Cache** | Clean Go module cache, build cache, and gopls |
| **Gradle Cache** | Gradle and Android build caches and old Gradle versions, downloaded again on the next build (permanent removal) |
| **Homebrew** | Clear Homebrew downloads, old versions and dependencies nothing uses |
| **IDE Cache** | Clean JetBrains, VS Code and Cursor caches, obsolete extensions and local history older than 90 days |
| **iOS Simulators** | Simulators with their apps, accounts and data, and old runtimes: you choose which ones to clean (never part of Clean All) |
| **Kotlin Native** | Kotlin/Native toolchains and dependencies untouched for 30+ days, and old Kotlin daemon logs (re-downloaded by Gradle) |
| **Node Versions** | Remove old Node versions from nvm, fnm, volta, asdf, mise and n (keeps the default and the newest per major) |
| **NuGet Cache** | Clear the global NuGet package cache (restored on dotnet build) |
| **Playwright** | Remove Playwright browser caches |
| **pnpm Store** | Clean pnpm package store and dlx/metadata caches |
| **Project Builds** | Clean node_modules, Next.js output, .NET bin/obj, Swift build products, Gradle/Kotlin (`build`, `.gradle`, `.kotlin`), Flutter (`build`, `.dart_tool`) and JS framework caches (`.turbo`, `.angular`, `.svelte-kit`, `.nuxt`, `.parcel-cache`) |
| **pub Cache** | Clear downloaded Dart/Flutter pub packages (re-fetched on pub get) |
| **Rust Targets** | Clean Rust project `target/` folders with cargo clean (permanent removal) |
| **Terminal Logs** | Remove old terminal log files |
| **Xcode Cache** | Clean DerivedData, device support, and build caches (keeps Archives) |
| **Zed Cache** | Remove Zed's downloaded runtimes, language servers, and logs |

## System

| Category | What it cleans |
|---|---|
| **App Leftovers** | Remove data from uninstalled apps (JetBrains, Trae, etc) |
| **Logs** | Remove log files untouched for 30+ days (permanent removal) |
| **System Data** | Caches of closed apps and of command-line tools, rebuilt when needed |
| **Temp Files** | Move what sat untouched in /tmp for 7+ days to the Trash |
| **Trash Bin** | Empty the Trash for good (not part of Clean All) |
| **Var Folders** | Clean /var/folders temp caches (Chrome, Metal, clang) |

## Apps & Browsers

| Category | What it cleans |
|---|---|
| **Adobe Cache** | Clear Adobe apps cache and media files |
| **App Cache** | Clear application caches |
| **Browser Cache** | Clear Safari, Chrome, Firefox cache |
| **Creative Apps** | Clean Canva, Affinity, Figma caches |
| **Google Cache** | Clear Chrome regenerable profile caches (AI models need aggressive mode) |
| **Notion Cache** | Remove Notion asset cache and GPU caches |
| **Old Downloads** | Move downloads untouched for 30+ days to the Trash |

## Communication

| Category | What it cleans |
|---|---|
| **Mail Attachments** | Copies of attachments opened in Mail, untouched for 30+ days |
| **Messages Attachments** | Clear the Messages cache (attachments stay: they are your message history) |
| **Messaging Apps** | Clean WhatsApp, Teams, Discord caches |
| **Slack Cache** | Clear Slack cache and temp files |

## Media

| Category | What it cleans |
|---|---|
| **Podcasts** | Remove downloaded episodes and caches |
| **Spotify Cache** | Clean Spotify offline cache |

## Jobs

| Category | What it cleans |
|---|---|
| **Your Jobs** | Cleanups you set up for this Mac, or that an agent proposed and you approved |

A **job** is a cleanup that only makes sense on some Macs — an app's cache, a
project's renders, a tool's leftovers — described by you instead of being a
fixed category. Open **Your jobs → Manage jobs** in the menu: each job says
where to look (folders, `*` in a path, name patterns), what may go (older than
N days, keep the newest N, larger than, only next to a marker file, skip while
an app is open), how it goes (Trash, for good, or a command run without a
shell) and when (when you say, weekly, or when free space runs low). It does
only what its live preview shows, and the preview is redone right before it
runs. Your whole home, `/`, `~/Library`, app data folders (Mail, Messages,
Keychains, containers…) and personal folders without a filter are refused.

**Ready-made** jobs ship with the app: TikTok LIVE Studio, Agent & test
leftovers (Maestro runs, simulator builds, tool outputs, replaced agent
versions) and Azure Functions Core Tools used to be categories — if you had
them, they're already active, and their old names still work in MCP — plus OBS replays, Unity, Figma and Steam caches. Jobs are JSON files in
`~/Library/Application Support/MAC-LIMPO/jobs`, so you can export, share and
import them. Agents can propose and run jobs over [MCP](agents.md#jobs).

Something missing? [Suggest a category](https://github.com/alexkads/MAC-LIMPO/issues/new?template=feature_request.yml) or [add one yourself](development.md#adding-a-cleaning-category).

### Project folders

Project Builds, Rust Targets and .NET SDKs look for build output in your
**project folders**, not in one fixed place. The list starts from the common
folders that exist on your Mac — `~/Projects`, `~/Developer`, `~/dev`, `~/src`,
`~/code`, `~/repos`, `~/workspace`, `~/source`, `~/git`, `~/Documents/GitHub`
(GitHub Desktop), `~/IdeaProjects`, `~/AndroidStudioProjects`, `~/StudioProjects`,
`~/RiderProjects`, `~/Sites`, `~/go/src` and `~/Desktop` — and adds the projects
other apps already know about: the ones Xcode built (DerivedData), the folders
opened in VS Code, Cursor, VSCodium and Windsurf, the recent projects of the
JetBrains IDEs and Android Studio, and Git's `safe.directory` entries. A folder
inside another one on the list is scanned once.

**Settings › Project Folders** shows the list with where each folder came from;
add any folder with **Add Folder…** or remove one with ✕ — your choice is kept.
Your whole home folder, `/`, `~/Library` and system folders can't be added: only
folders where the usual project markers make sense.

### Project build safeguards

Project Builds scans the project folders and only offers artifacts larger than 50 MB.
Next.js output requires a `next` dependency in `package.json`; .NET `bin`/`obj`
requires a sibling `.csproj`, `.fsproj`, or `.vbproj`; Swift products require
`Package.swift`. Swift checkouts, editable dependencies, and workspace state stay.
Symbolic links and unrelated hidden folders are skipped. For these new artifacts,
projects with a running process whose working directory is in that project (or its
monorepo parent) are skipped — `node_modules` and `build` included. Next.js lock files also prevent cleanup. If process
inspection fails, the new artifacts are kept. Eligibility is checked again after
measurement, before moving items to the Trash. This is a best-effort check; a
process can start after inspection.

Combined scan estimates use the union of reported filesystem paths, so a cache
covered by System Data and a dedicated cleaner is counted once. Individual cards
still show what that category covers. Docker and other tool-reported amounts
without filesystem paths remain estimates; hard links and APFS clones can also
make the actual free-space change differ.

### What stays because it is in use

Whatever an open app or a running process uses is kept and listed under *In use now*
with the reason: an MCP server started by `npx` or `uvx`, a Playwright browser, a Node
version, the caches of an open app, DerivedData while `xcodebuild` runs. It is checked
again right before each removal.

### Docker

Docker is only cleaned on this Mac: when the current context (or `DOCKER_HOST`) points to
another machine, nothing is measured or removed there. Stopped containers stay — a
database created without a named volume lives inside them — and so do networks. Only
**Docker full cleanup** removes them.

### iOS Simulators

Each simulator is a line with its runtime, installed apps and size. Erasing one deletes its
apps, accounts and data for good, so you tick them one by one; a running simulator can't be
ticked. Old runtimes are listed too: removing one keeps its simulators, which open again
after you download it.

### Cargo home (`~/.cargo`)

Cargo/Rust moves to the Trash everything in `~/.cargo` that Cargo downloads or
extracts again on its own: `registry/cache`, `registry/index`, `registry/src`
(extracted crate sources), `git` and `advisory-dbs` (RustSec clones used by
cargo-audit and cargo-deny). Registry dependencies don't recompile after that —
their fingerprint is the version, not the file dates. Installed tools (`bin/`),
`config.toml`, `credentials.toml`, `env` and `tools/` are never touched. The
workspaces' `build-dir` (`~/.cargo/build/<hash>`) is its own category, below.

### Cargo build cache (`~/.cargo/build`)

This category only shows up when your Cargo is set up this way (or an old setup
left folders there); with Cargo's default, compiled dependencies live in each
project's `target/` and Rust Targets covers them. With Cargo's `build.build-dir = "{cargo-cache-home}/build/{workspace-path-hash}"`
(Cargo 1.91+), compiled dependencies, incremental data and build scripts of every
Rust project live in `~/.cargo/build/<2 hex>/<14 hex>` — one folder per workspace
and per worktree, often the largest folder on the disk. Cargo Build Cache measures
every one of them and deletes them for good (in the Trash they wouldn't free any
space); each project compiles its dependencies again on its next build. A folder
with a Cargo build running (its lock is held) or built in the last hour is kept —
between two builds the lock is free and a session may be compiling there — and is
listed with the reason in the row's tooltip, outside the total.

### Android: SDK, emulators and Gradle

Three categories, because the risk is different in each one:

- **Gradle Cache** — `caches`, `daemon` and `.tmp` in `~/.gradle`, the wrapper distributions
  except the two used most recently, and `~/.android/build-cache` and `~/.android/cache`.
  Everything is downloaded or built again. While any Gradle process is running (an idle
  daemon or the Kotlin daemon included) nothing is touched, and the row says so.
- **Android SDK** — only what nobody uses. A system image stays while an emulator's
  `config.ini` points to it. Older NDKs stay while a project in your project folders asks
  for that version: in the Gradle files, `gradle.properties`, the version catalog,
  `buildSrc`, or through Flutter and React Native. The newest NDK always stays. What is
  kept is listed with who uses it, outside the total. If an emulator's settings can't be
  read, no system image is removed.
- **Android Emulators** — each emulator with its Android version, size and last use. They
  hold apps, accounts and data that can't be recreated, so they are never part of
  *Clean All*, Shortcuts or AI agents, in any mode, and don't count in the total you can
  free. Open the row, tick the ones you want and review: they go to the Trash, never
  deleted directly. A running emulator can't be ticked. To bring one back, use *Put Back*
  in the Trash on both the `.avd` folder and the `.ini` file.

### Rust workspaces

Rust Targets discovers `Cargo.toml` files recursively under the project folders, including
Tauri applications, workspace members and Git worktrees made by any tool — a
checkout whose `.git` is a file — even inside hidden folders (`.wt-feature`,
`.<tool>/worktrees/<name>`). It also finds Cargo output folders by their
fingerprint (`.rustc_info.json` plus Cargo's `CACHEDIR.TAG`) up to five levels
inside hidden home folders (installer caches, worktrees kept by tools) and in
`/tmp`. Outputs in worktrees and in `/tmp` only count after an hour without a
build, since a session may still be using them. It asks `cargo metadata --no-deps
--offline` for the output directories, from the manifest's directory so that
project-local Cargo configuration applies. Shared workspace output is counted
once. All nonempty caches are eligible; the former 50 MB cutoff is removed.
Active builds are listed as skipped and excluded from the reclaimable estimate.

What Rust Targets finds but keeps is not hidden: the row shows "X GB kept" and its
tooltip lists each folder with the reason (a worktree built in the last hour). Kept
folders are not counted in the total. A project's `build-dir` in `~/.cargo/build`
belongs to Cargo Build Cache, but a build running there still keeps its `target/`
out of the cleanup.

For validated outputs, cleanup runs `cargo clean --offline`, pinned to the measured
output path. It removes build artifacts permanently; sources, manifests, lockfiles,
and Cargo configuration are preserved. The confirmation explains this. Cache tags
and source paths are checked before cleanup. Older outputs with a rustc fingerprint
but no cache tag are still detected; their contents go through the existing Trash
cleanup instead of bypassing modern Cargo’s cache-tag protection. Cargo toolchains are never installed
automatically. Without a usable Cargo toolchain, known conventional caches retain
the previous Trash-based cleanup. Docker mount points keep their root directory;
only their contents are cleaned. Hidden installer caches remain supported.
