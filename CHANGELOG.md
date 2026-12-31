# Changelog

Todas as mudanças notáveis neste projeto serão documentadas neste arquivo.

O formato é baseado em [Keep a Changelog](https://keepachangelog.com/pt-BR/1.0.0/),
e este projeto adere ao [Semantic Versioning](https://semver.org/lang/pt-BR/).

## [Unreleased]

### ✨ Adicionado
- **Android separado em três categorias** (#42): **Gradle Cache** (caches do Gradle e do Android e distribuições antigas do wrapper), **Android Emulators** (uma linha por emulador, com versão do Android, tamanho e último uso; você marca um a um e eles vão para o Lixo) e **Android SDK**, agora só com imagens de sistema que nenhum emulador usa e NDKs antigos que nenhum projeto pede. O que está em uso aparece como guardado, com o nome de quem usa.
- **Atalhos, Spotlight e Siri de verdade** (#30): o bundle agora leva o `Metadata.appintents` (o `swift build` não o gerava, então os atalhos nem apareciam no sistema). Novos: **Limpar categoria** e **Medir categoria** (cada categoria é uma entidade, achada pelo nome, também no Spotlight), **Espaço livre**, **Dica de armazenamento** (Apple Intelligence local), **Abrir o Disk X-Ray** e **Abrir o MAC-LIMPO**, com frases em português. Limpar sempre pede confirmação e diz se vai para o Lixo ou sai de vez; o popover se atualiza depois. Dá para pôr qualquer um na Central de Controle pelo controle "Atalho" do macOS.
- **Aviso no fim da limpeza**: terminada com o popover fechado, sai uma notificação com **Mostrar Resultado** e, se algo foi para o Lixo, **Esvaziar o Lixo…** (abre a Revisão; nunca esvazia direto).
- **Barras na GPU (Metal)**: a barra do disco cresce até o valor e um brilho passa sobre o que dá para liberar; o progresso da primeira verificação, da limpeza (listras que correm, faíscas e a frente iluminada) e da varredura do Disk X-Ray também. Todos os temas (halo nos neon); Reduzir Movimento desliga a animação e Reduzir Transparência/Aumentar Contraste, o brilho e o halo.
- **Jobs de limpeza** (#31): limpezas que só fazem sentido em alguns Macs viram jobs que você monta no menu (**Seus jobs › Gerenciar jobs**): onde procurar (pastas, `*` no caminho, padrões de nome), o que pode sair (idade, manter os N mais novos, tamanho, só ao lado de um arquivo, pular com um app aberto), como sai (Lixo, de vez ou comando sem shell) e quando (manual, semanal ou com pouco espaço). Só sai o que a prévia mostra, refeita na hora de rodar; a home, `~/Library`, dados de apps e pastas pessoais sem filtro são recusados. Jobs prontos na galeria e arquivos JSON para exportar e importar.
- **Jobs pelo MCP** (#31): `jobs_list`, `templates_list`, `job_preview`, `job_propose`, `job_run` e `job_history`. O agente propõe e você aprova no menu; `job_run` pede a sua confirmação (com notificação), a menos que você tenha liberado aquele job.
- **MAC-LIMPO conversa com agentes de IA (MCP)** (#28): `MAC-LIMPO --mcp` é um servidor MCP para Claude Desktop, Claude Code, Cursor, VS Code e Windsurf, com as ferramentas `disk_status`, `dev_environment`, `list_categories`, `scan`, `project_artifacts`, `clean_project` e `clean`. Em **Ajustes → Agentes de IA**, um clique conecta cada cliente instalado (preservando o resto do arquivo, com cópia do original) ou copia a configuração. As ferramentas que apagam são marcadas como destrutivas, `clean` exige as categorias pelo nome e não esvazia o Lixo, e `clean_project` só leva para o Lixo pastas provadas pelo manifesto e de projetos parados.
- **Disco crítico puxa a conversa**: conectar o Claude Code instala dois hooks que avisam o Claude no início da sessão (menos de 40 GB livres) e nas mensagens (menos de 15 GB, no máximo a cada 30 min) — ele mesmo propõe o que limpar. Com o app aberto, uma notificação avisa quando o disco fica crítico. `MAC-LIMPO --disk-status` mostra o estado pelo Terminal.
- **Seu ambiente dev**: os Ajustes mostram quanto Node.js, .NET, Swift & Xcode, Kotlin & Android, Flutter & Dart e Rust ocupam, e o `dev_environment` detecta as ferramentas e versões instaladas.
- **Kotlin Native** e **Dart Analysis**: categorias novas para o `~/.konan` do Kotlin Multiplatform (o que ficou 30 dias sem uso) e o cache do analisador do Dart (`~/.dartServer`). Project Builds passa a reconhecer `.dart_tool`, `.gradle`, `.kotlin`, `.turbo`, `.angular`, `.svelte-kit`, `.nuxt` e `.parcel-cache`, sempre com o manifesto ao lado e o projeto parado.
- **Node Versions para qualquer gerenciador** (#31): além do nvm (agora respeitando `NVM_DIR`), entram as versões antigas do fnm, volta, asdf, mise e n, com a mesma regra — fica a padrão de cada um e a mais nova de cada major. A lista é refeita a cada scan, não só quando o app abre.
- **Ferramentas achadas como no Terminal** (#31): o app lê uma vez o `PATH` do seu shell de login (com limite de 5 s) e soma as pastas do rustup, asdf, mise, volta, nvm/fnm, `~/.dotnet`, fvm/Flutter e Nix. Antes, `cargo`, `node` ou `dotnet` fora do Homebrew não eram achados, e o Rust Targets caía no modo simples.
- **Pastas de projeto descobertas, não fixas em `~/Projects`** (#31): Project Builds, Rust Targets e .NET passam a olhar as pastas comuns que existirem (`~/Developer`, `~/Documents/GitHub`, `~/IdeaProjects`, `~/AndroidStudioProjects`, `~/Sites`, `~/go/src`, `~/Desktop`…) e os projetos que o Xcode, o VS Code/Cursor, os IDEs JetBrains e o `safe.directory` do git já conhecem. Em **Ajustes › Pastas de Projeto** dá para ver de onde veio cada uma, acrescentar e tirar; a escolha fica guardada. A home inteira, `/` e `~/Library` são recusadas. Quem não usava `~/Projects` via zero nessas categorias.
- **Popover redesenhado, igual em todos os temas** (#26): abre respondendo quanto dá para liberar, com a barra do disco dividida em usado, liberável e livre, e a lista do maior para o menor; as categorias vazias ficam recolhidas no fim. Clicar numa categoria mostra as pastas, como ela sai e "Limpar só esta". Limpar passa sempre por **Revisar**, que separa o que sai de vez do que vai para o Lixo e deixa desmarcar; depois vêm o progresso por categoria e o resultado, que mostra quanto ainda está no Lixo (com "Esvaziar o Lixo") e os erros com o motivo e "Tentar de novo". O que está em uso (build rodando) e o que precisa de Acesso Total ao Disco têm seção própria, e os Ajustes ganharam tela própria. Liquid Glass, Clássico, Cyberpunk e Matrix agora têm a mesma estrutura; o tema muda só a aparência.
- **Cargo Build Cache**: categoria nova para o `~/.cargo/build`, o build-dir do Cargo onde ficam as dependências compiladas de todos os projetos Rust (96 GB aqui). Antes ele ficava dentro de Rust Targets, misturado às pastas `target/`, e quase tudo ficava de fora por proteções (14 dias sem build, cache-fonte das worktrees) — o Disk X-Ray mostrava 109 GB no `~/.cargo` e o popover quase nada. Agora cada pasta conta no total e sai de vez (na Lixeira não liberaria espaço); só fica a que tem build em andamento ou teve build na última hora, listada na dica com o motivo. Rust Targets volta a cuidar só dos `target/`.
- **Cargo/Rust cobre o `~/.cargo` inteiro que se regenera**: além de `registry/cache`, `registry/index` e `git`, entram as fontes extraídas dos crates (`registry/src`, 2,5 GB aqui) e as bases do RustSec (`advisory-dbs`). Tudo vai para a Lixeira e o Cargo baixa ou extrai de novo; as dependências do registry não recompilam. `bin/`, `config.toml`, `credentials.toml`, `env` e `tools/` nunca saem, e o `~/.cargo/build` continua em Rust Targets, limpo com `cargo clean` por workspace.
- **Rust Targets acha os caches órfãos e guarda a fonte das worktrees**: as pastas de `~/.cargo/build` cujo workspace já não existe entram na limpeza depois de 14 dias sem build. Em repositórios com worktrees, o cache usado por último fica de fora da limpeza enquanto tiver menos de 14 dias: é dele que as worktrees novas copiam as dependências já compiladas.
- **Vigia de travamento**: quando a thread principal fica presa por mais de 2 s (popover congelado), o app grava sozinho a pilha de todas as threads com o `sample` do macOS em `~/Library/Logs/MAC-LIMPO/hang-<data>.txt` (os 10 mais recentes) e registra no log quanto tempo ficou travado. O macOS não guarda relatório de travamento de app de barra de menus, então não havia como achar a causa dos congelamentos que obrigavam a forçar o encerramento.
- **AI Agents & Test Runs**: nova categoria para sobras de agentes de IA e de testes — execuções do Maestro com mais de 7 dias (`~/.maestro/tests`, ~135 MB de log de simulador cada), builds de simulador do app Claude paradas há 7 dias, `tool-results` das sessões do Claude Code sem uso há 30 dias (a transcrição fica), versões antigas do Codex (`~/.codex/packages/*/releases`, preservando a `current`) e dos agentes do Coding Assistant do Xcode (fica a mais nova de cada).
- **Rust Targets acha os targets das worktrees e dos scratchpads**: entra nas worktrees de agentes dentro dos projetos (`.claude/worktrees`, `.codex/worktrees`, `.worktrees`), desce até 5 níveis nas pastas ocultas da home (`~/.codex/worktrees/<nome>/target`) e varre os scratchpads do Claude Code em `/tmp/claude-<uid>`. Targets de worktree e scratchpad só entram depois de uma hora sem build.
- **IDE Cache** cobre as extensões obsoletas do Antigravity IDE (`~/.antigravity-ide/extensions`) e **Dev Packages** limpa `~/.gradle/.tmp`.
- **Caminhos com curinga e "manter a mais nova"** nos serviços baseados em caminho (`CleanTarget(keepNewest:)`).
- **Cargo clean por workspace**: Rust Targets consulta os diretórios reais de saída via Cargo, inclui caches abaixo de 50 MB, elimina duplicatas de workspace e executa `cargo clean` nos projetos validados; builds ativos ficam fora do total. A confirmação informa a remoção definitiva dos artefatos.
- **Artefatos de projetos Next.js, .NET e Swift**: Project Builds reconhece `.next`, `bin`/`obj` e produtos Swift com manifesto; preserva dependências Swift editáveis, ignora links e verifica processos ativos antes da limpeza.
- **Estimativa conjunta por caminhos únicos**: confirmação de limpeza e scan dos Atalhos/Siri unem os caminhos medidos pelos serviços, evitando somar novamente caches já abrangidos por System Data.
- **Atualização automática, como no VintageLightbox**: com as Command Line Tools ou o Xcode, a versão nova é compilada sozinha em segundo plano (`nice`), sem clique e sem fechar o app — o `install.sh --in-background` troca o bundle no disco; a faixa diz "Versão X instalada — entra na próxima abertura, ou Reabrir Agora" e sai uma notificação. A versão instalada é conferida no disco; uma falha não é retentada sozinha por 24 h; uma trava impede dois instaladores e um app reaberto no meio retoma o acompanhamento.
- **Aviso de versão nova**: como no VintageLightbox, sem GitHub Actions nem conta de desenvolvedor da Apple. O app lê `docs/updates.json` (raw.githubusercontent, com o GitHub Pages de reserva) ao abrir e de hora em hora; com versão nova, o ícone da barra de menus ganha um ponto, o popover mostra uma faixa com as novidades (Atualizar · Novidades · Depois) e sai uma notificação do macOS, uma vez por versão. *Atualizar* roda o `install.sh` em segundo plano e o app reabre sozinho na versão nova; sem ferramentas de compilação, abre a página de download. *Procurar Atualizações…* nos Ajustes.
- **Inglês e português**: o app inteiro (popover, Disk X-Ray, alertas, mensagens de escaneamento e de erro, App Intents) segue o idioma do macOS — português do Brasil ou inglês. Textos que estavam em português no código viraram inglês com tradução; os nomes das categorias ganharam `displayName` traduzido (o `rawValue` segue como identidade). Catálogo em `Localization/Localizable.xcstrings`, atualizado por `make strings`; um teste falha se faltar tradução ou se um marcador (`%@`) mudar. A recomendação da Apple Intelligence responde no idioma do sistema.
- **Site no idioma do navegador**: a primeira visita de um navegador em português vai para `/pt/`; a escolha no seletor de idioma fica guardada.
- **Boas-vindas depois de instalar**: o app só existe na barra de menus, então depois de instalar ninguém sabia onde ele estava. Agora um balão sai do próprio ícone ("MAC-LIMPO lives here in the menu bar"), com *Open MAC-LIMPO* e *Got It*; se o ícone estiver escondido (notch, barra cheia), um alerta diz onde procurar. Aparece quando o `install.sh` ou o `.pkg` abrem o app e na primeira execução.
- **Disk X-Ray — lupa com pinça**: amplia o mapa até 10⁸× (um arquivo de 1 KB num disco inteiro) com pinça, roda do mouse ou ⌥ + rolar, sem precisar clicar na janela antes; arrastar/rolar desloca com inércia, e o mapa redesenha nítido durante o gesto, com camadas por baixo para nunca sobrar borda vazia. O layout é só o squarified dos tamanhos — ampliar não muda a arrumação, e a área fica proporcional ao tamanho em qualquer zoom.
- **Disk X-Ray — ir até a seleção**: ⌘↩ ou *Magnify to Fit* voa até o item, por menor que seja; selecionar na árvore ou em Largest Files leva o mapa até ele sem exagero (no máximo até a pasta dele encher a tela), e itens pequenos demais para o contorno ganham um pino com nome e tamanho. A caixa azul desliza até a nova seleção, com um pulso ao chegar.
- **Disk X-Ray — modo 3D (Metal)**: botão de cubo na barra de ferramentas; a GPU desenha o mapa como almofadas iluminadas (cushion treemap), com as pastas aparecendo como vincos, nítido quadro a quadro em qualquer zoom. O 2D continua o mesmo de antes e é o padrão.
- **Disk X-Ray — nomes e tooltip**: botão *Labels* liga/desliga os nomes dos blocos e cabeçalhos (2D e 3D); parar o ponteiro sobre um bloco mostra o nome e o tamanho numa bandeirinha 3D, como um tooltip, que vira de lado perto da borda.
- **.NET — modo agressivo**: remove SDKs de majors fora de suporte (6, 7) e bandas superadas do mesmo `major.minor` (9.0.102 com 9.0.306 instalado), preservando o SDK mais novo e a banda fixada por qualquer `global.json`; e desinstala workloads (MAUI, Android, iOS, Aspire 8…) que nenhum projeto em `~/Projects` e pastas afins usa — vários GB em `packs/`.
- **Homebrew**: além do cache, roda `brew cleanup --prune=all` (versões antigas, downloads, links quebrados) e `brew autoremove` (dependências órfãs), e lista as ferramentas grandes que você instalou e das quais nada depende, com o comando para remover.
- **iOS Simulators — runtimes órfãos**: o card aponta runtimes que o Xcode não usa mais e que continuam em `/System/Library/AssetsV2` (sobra do `simctl runtime delete`, que só desregistra), com o tamanho e o comando para remover pelo Terminal da Recuperação — a pasta é protegida pelo SIP, nem `sudo rm` apaga.
- **Docker — limpeza total (opcional)**: novo ajuste "Docker full cleanup" para máquinas de desenvolvimento. Para todos os contêineres e remove contêineres (com os logs), todas as imagens, **todos os volumes — bancos de dados incluídos**, build cache e redes. Desligado por padrão, não fica salvo entre aberturas do app e sempre pede confirmação. O card lista cada volume que será apagado.
- **Docker — caches em uso visíveis**: o card mostra os volumes de cache de build presos a um contêiner (ex.: `cargo-target` 10 GB em `recordarfotos-dev-api-1`), e volumes `*-cargo` (CARGO_HOME) passam a contar como cache.
- **Liquid Glass é o tema principal e todo nativo**: padrão para quem nunca escolheu tema e primeiro no seletor. O popover usa só componentes do sistema — `List` com `Section`, `Gauge` circular, `LabeledContent`, `Picker`, `Toggle`, `ProgressView`, `NSSearchField` — e painéis de confirmação, progresso e resultado em vidro nativo. Classic, Cyberpunk e Matrix mantêm o visual próprio.
- **Tema Liquid Glass**: tema com o vidro nativo da Apple (`glassEffect`, `GlassEffectContainer`, botões `.glass`/`.glassProminent`) nos controles e na navegação; conteúdo em preenchimentos semânticos, sem vidro sobre vidro. Respeita Reduzir Transparência, Aumentar Contraste e Reduzir Movimento.
- **Disk X-Ray com cara nova**: cores por categoria de arquivo (Vídeo, Imagens, Código, Discos virtuais…), cabeçalho com a barra do disco e cartões por categoria, painel de tipos, mapa squarified com pastas agrupadas, ladrilhos arredondados e rótulos, trilha de navegação, tamanhos no padrão do Finder e toolbar nativa da janela.
- **Instalação por script** (`docs/install.sh`): compila e instala na própria máquina, sem depender de certificado de desenvolvedor.
- **Disk X-Ray = WinDirStat no Mac** (substitui o Disk Map): port fiel da janela principal do [WinDirStat](https://github.com/windirstat/windirstat) — árvore "All Files" / "Largest Files", lista de extensões e treemap cushion sincronizados, com o layout "Rows", o sombreamento, a paleta e os padrões do código original. O scanner segue o motor do WinDirStat: leitura em lote por pasta com `getattrlistbulk(2)` (o equivalente ao `NtQueryDirectoryFile`) e workers paralelos — ~2,9 milhões de itens em ~16 s, contra ~55 s com `fts` (espaço físico real, hardlinks uma vez, montagens virtuais fora); `<Free Space>` (F6) e `<Unknown>` (F7) fecham a conta com o disco inteiro.
- **.NET SDKs**: nova categoria que remove patches superados de SDKs, runtimes e targeting packs em `/usr/local/share/dotnet` (uma senha de admin) e `~/.dotnet`. Mantém o mais novo de cada *feature band* (SDK) e de cada `major.minor` (runtime/pack); previews e packs de workload nunca são tocados.
- **Cargo/Rust**: remove toolchains rustup fixadas em versão que já foram superadas (canais, `default_toolchain` e `[overrides]` ficam) e o lixo de `~/.rustup/{downloads,tmp}`.
- **IDE Cache**: apaga extensões que o próprio editor marcou em `extensions/.obsolete` (VS Code, Cursor, Trae, Antigravity, Windsurf, Kiro) e entradas do histórico local (`User/History`) sem toque há mais de 90 dias.
- **Docker**: remove a cópia em `com.docker.install/in_progress` só quando a versão em staging não é mais nova que a instalada — uma atualização pendente é preservada.
- Novos caminhos: cache do Yarn Berry (`~/.yarn/berry/cache`), `DocumentationCache` do Xcode e índice do Continue (`~/.continue/index`).


### 🐛 Corrigido
- **O número mostrado é o que a limpeza leva** (#46): Messages Attachments somava os anexos, que nunca saem (agora aparecem como guardados); Creative Apps contava dados do Affinity e do CCLibrary; App Cache contava o índice do Mail e ainda o somava como liberado; Temp Files contava um cache do Safari que sempre pulava; Docker somava todas as imagens sem uso quando só as sem tag saem.
- **Logs olha a idade de cada arquivo** (#46): valia a data da pasta, que não muda quando um log dentro dela cresce — uma pasta de log em uso podia sair inteira.
- **A Revisão diz o que o modo agressivo acrescenta** (#46), categoria por categoria: todas as imagens do Docker, modelos de IA (inclusive os criados por você), snapshots do Time Machine, SDKs. Esses avisos existiam no código e nunca apareciam.
- **"Vai para o Lixo" só quando vai** (#46): os SDKs do .NET do sistema saem de vez e agora a tela diz isso; Messages, Creative Apps e App Cache passaram a ir para o Lixo. Cargo/Rust confere as toolchains antigas a cada limpeza, não só ao abrir o app.
- **Atualizar o app não derruba mais as ferramentas dos agentes de IA** (#48): o instalador (`.pkg` e `install.sh`) matava o servidor MCP junto com o app, e o Claude Desktop não o reabria — as ferramentas sumiam sem aviso até reiniciar o cliente. Agora o servidor fica, troca a si mesmo pela versão nova quando está ocioso, avisa o cliente (`tools/list_changed`) e diz na resposta seguinte para qual versão passou.
- **O servidor MCP atende em paralelo e responde dentro do tempo do cliente** (#48): um `ping` durante um `scan` completo esperava 36 s; agora responde na hora. `scan`, `dev_environment` e `clean` respondem em até 45 s com o que ficou pronto e seguem em segundo plano — repetir a chamada pega o resto, sem medir nem limpar duas vezes. `job_run` espera 40 s por padrão (eram 90). Pedido cancelado é descartado, e quem manda `progressToken` recebe o andamento.
- **O popover se atualiza depois de uma limpeza feita por um agente**: antes continuava mostrando os tamanhos antigos.
- **O Limpar Tudo só leva o que volta**: uma revisão de todas as categorias achou dados tratados como cache, no mesmo tipo de defeito dos emuladores do Android.
  - **iOS Simulators** zerava todos os simuladores desligados, com apps, contas e bancos. Agora você escolhe um a um, fora do Limpar Tudo; **Xcode Cache** não apaga mais simulador parado há 90 dias.
  - **Docker** apagava contêineres parados e, com eles, bancos sem volume nomeado; agora ficam, a não ser na limpeza total. E só age no Docker deste Mac: com o contexto apontado para um servidor, os comandos rodavam lá.
  - **System Data** esvaziava `~/Library/Caches` e `~/.cache` inteiros, o banco de sincronização do iCloud Drive, os logs e os dicionários. Agora só saem caches de apps fechados e de ferramentas conhecidas, e a limpeza não roda mais comandos que o scan não mostrava.
  - **IDE Cache** apagava de vez os ajustes, scratches e plugins das versões anteriores das IDEs JetBrains; ficam, assim como o Local History. O resto vai para o Lixo, como a Revisão já dizia.
  - **Podcasts**, **Postman**, **Insomnia**, **Slack** e **AI Tools** levavam biblioteca, histórico, login ou conversas junto com o cache.
  - **Dev Packages** não roda mais `yarn cache clean`, `go clean -modcache` nem `brew cleanup`, e **Mail Attachments** só leva cópias paradas há 30 dias, para o Lixo.
- **O que está em uso fica**, com o nome de quem usa: servidor MCP aberto pelo `npx`, navegador do Playwright, versão do Node rodando ou com pacotes globais, app aberto, DerivedData durante um `xcodebuild`, `node_modules` de projeto com servidor no ar.
- **Agentes de IA** não rodam mais todos os seus jobs de uma vez pelo `clean`, e um job com `~/Library/*` não alcança mais Mail, Mensagens e chaves. O atalho **Clean Mac Storage** pula o Docker quando a limpeza total está ligada.
- **Android SDK não dá como sem uso o que não conseguiu conferir** (#42): o NDK escolhido por script (`ndk/27.*`), pelo `.cargo/config.toml` ou por `ANDROID_NDK_HOME` agora fica — o `cargo ndk` não baixa outro sozinho. Pasta de projetos sem permissão de leitura e shell de login que não responde também guardam tudo, com o motivo.
- **Emulador e Gradle ligados são reconhecidos pelo processo**, não pelo texto da linha de comando: um script ou agente que só cita `emulator -avd` não bloqueia mais o emulador desligado.
- **"Em uso agora" abre e mostra cada item guardado com o motivo**, que antes só aparecia ao parar o ponteiro.
- **Limpar Tudo não apaga mais os emuladores do Android** (#42): a categoria Android SDK removia `~/.android/avd` e todas as imagens de sistema de vez, sem dizer. Emulador agora fica fora do Limpar Tudo, dos Atalhos e dos agentes de IA em qualquer modo, e emulador ligado não pode ser escolhido. App Leftovers também não leva mais o SDK (modo agressivo) enquanto houver emulador.
- **O cache do Gradle não sai com o Gradle rodando** (#42), e o total mostrado é o que a limpeza libera: antes contava todas as distribuições do wrapper, mas guardava as duas mais novas. Dev Packages não limpa mais o `~/.gradle`.
- **Xcode Cache não apaga mais `.build` de pacotes SwiftPM** (#31): ele procurava `.build` com `find` em `~/Developer`, `~/Projects` e `~/Documents` e apagava de vez a pasta inteira, com os checkouts editados das dependências, sem mostrar isso no scan. Os produtos do SwiftPM continuam saindo pelo Project Builds, que leva só `debug`/`release` e manda para o Lixo.
- **System Data não apaga mais `node_modules`** (#31): ele apagava de vez os `node_modules` com mais de 100 MB parados há 30 dias em `~/Documents`, `~/Desktop`, `~/Projects` e `~/Developer`, sem conferir o `package.json` ao lado nem se o projeto estava em uso, e montava um `find` com o caminho direto no shell. Esse lixo é do **Project Builds**, que exige o manifesto, pula projeto aberto e manda para o Lixo.
- **Rust Targets mostra o `~/.cargo/build`**: worktrees do Git em pasta oculta (`RecordarFotos/.wt-vlb-projetor-63`) não eram varridas, então o build-dir delas ficava sem dono e só entrava na limpeza depois de 14 dias parado. Agora entram, com a mesma regra das worktrees de agentes (fora se tiveram build na última hora). E o que a categoria guarda de propósito deixou de sumir: a linha mostra "X GB guardados" e a dica lista cada pasta com o motivo (fonte das worktrees novas, worktree com build na última hora, pasta sem projeto encontrado com menos de 14 dias), sem somar ao total.
- **Rust Targets com `build-dir` separado** (Cargo 1.91+, ex. `build-dir = "{cargo-cache-home}/build/{workspace-path-hash}"`): o `target/` e o diretório de build (`~/.cargo/build/<hash>`, onde fica quase todo o peso) viraram um item só por workspace — medidos juntos, limpos por um único `cargo clean` e pulados se houver build em qualquer um dos dois. Antes cada pasta era um item à parte: um `cargo check` travava só o build-dir e o `target/` era apagado no meio do build, e o total contava como livre o build-dir de um build em andamento.
- **Temp Files — scratchpads parados no /tmp**: a pasta `/tmp/claude-<uid>`, onde o Claude Code guarda um scratchpad por sessão, sempre tinha alguma sessão escrevendo e por isso nunca ficava 7 dias parada — um `target` do Rust abandonado ali (9,5 GB) nunca saía. Agora cada `<projeto>/<sessão>` é julgada pela própria idade, com as mesmas regras de dono e de socket/FIFO, e vai para a Lixeira.
- **Escaneamento lendo o disco sem parar**: quando a categoria de projetos passava do prazo de 7 minutos, o escaneamento era só abandonado e o `du` seguia medindo as centenas de `node_modules` de `~/Projects` em segundo plano; cada atualização somava mais uma varredura, e o SSD ficava ocupado por dias. Agora o prazo cancela o escaneamento e encerra o `du`, que também roda com prioridade baixa de disco, e um `node_modules` que não mudou desde a última medição não é medido de novo.
- **Rust Targets — caches de build em pastas ocultas**: a categoria só procurava `target/` com `Cargo.toml` ao lado em `~/Projects`, e deixava de fora o cache que instaladores guardam na home (`~/.vintagelightbox/target-gpui`, 11 GB). Agora procura também em `~/.algo` e `~/.algo/qualquer`, identificando pelo `CACHEDIR.TAG` do cargo + `.rustc_info.json`, e considera `.cargo-build-lock` e `.cargo-artifact-lock` para não limpar durante um build.
- **Atualização automática de quem instalou pelo `.pkg`**: com o Xcode ou as Command Line Tools, o app compilava a versão nova por 2–5 min e falhava no fim — a cópia do `.pkg` é do root e o `sudo` não tem terminal em segundo plano —, de novo a cada 24 h. Agora essa cópia vai direto para a página da versão, e o `install.sh` em segundo plano para antes de compilar quando não pode trocar o app (o que também vale para apps de versões anteriores).
- **`install.sh` nunca compila a `main` escondido**: se a API do GitHub não respondia (limite de 60 pedidos por hora por IP), ele caía na `main`. Agora pergunta à API, depois ao redirecionamento da página de releases, depois ao site; sem resposta, para com uma mensagem clara.
- **Atualizar não deixa mais o Mac sem o app**: o `install.sh` apagava o app instalado antes de copiar o novo — com o disco cheio, o usuário ficava sem nenhum. Agora copia ao lado e troca por renomeação; uma cópia que falha mantém o instalado.
- **Faixa presa em "atualizando"**: um logout ou reinício no meio do build deixava a trava sem status, e o app parava de procurar atualizações até ela vencer, 3 h depois. A trava agora guarda o PID do instalador (conferido pela hora de início, para um PID reaproveitado não contar); sem processo vivo ela é solta ao abrir, e um instalador que morre durante o acompanhamento vira falha.
- **Procurar Atualizações não recompila a versão já instalada**: depois de uma instalação em segundo plano, o app ainda aberto comparava só com a própria versão e compilava tudo de novo; agora compara com a do disco e oferece **Reabrir Agora**.
- **Limpar Tudo não esvazia mais a Lixeira**: a categoria Lixo rodava quase no fim e apagava de vez o que as outras tinham acabado de mandar para a Lixeira — justo o que a confirmação prometia que dava para restaurar. Agora o Lixo fica fora do Limpar Tudo (e do atalho da Siri), a confirmação dele diz que esvaziar é definitivo, e a limpeza não trava mais a interface.
- **Downloads Antigos vão para a Lixeira**: antes eram apagados de vez pela data do item de cima — uma pasta antiga com arquivos editados ontem sumia inteira. Agora só sai o que foi baixado há mais de 30 dias e não mudou nada nesse período, nem lá dentro.
- **Arquivos Temporários não esvaziam mais o `/tmp`**: ele também caía na lista genérica e era apagado inteiro, sem filtro de idade, levando sockets de sessões abertas (ssh-agent, tmux). Agora só sai o que é seu, está parado há 7 dias e não tem socket nem pipe — e vai para a Lixeira.
- **Snapshots do Time Machine só no modo agressivo**: Dados do Sistema pedia a senha de administrador e apagava todos os snapshots locais em toda limpeza. Agora só com a Limpeza agressiva ligada, e a confirmação avisa.
- **Restos de Apps sem falso positivo**: um app contava como desinstalado se não existisse `/Applications/<nome exato>.app` — VS Code em `~/Applications` ou IDEs do JetBrains Toolbox perdiam os ajustes, de vez. Agora o app é procurado pelo bundle id no Mac inteiro, a pasta precisa estar parada há 90 dias, pasta que guarda app nunca sai, o Android SDK (usado também por Flutter e React Native) só sai no modo agressivo, e tudo vai para a Lixeira.
- **Cache de IDEs preserva o `workspaceStorage`**: o estado de cada projeto do VS Code e do Cursor, com o histórico de chat, era apagado inteiro e de vez. Agora só sai o de projeto que não existe mais e está parado há 60 dias, para a Lixeira.
- **Cache do Xcode mantém os Archives**: os dSYMs das versões publicadas e a configuração do SwiftPM (`~/Library/org.swift.swiftpm`) eram apagados como se fossem cache.
- **Builds de Projetos só leva saída de build comprovada**: qualquer `build/` ou `dist/` acima de 50 MB em `~/Projects` saía de vez — inclusive recursos versionados do electron-builder. Agora `build/` só com Gradle ou Flutter ao lado, `dist/` só com pacote Python, e tudo vai para a Lixeira.
- **"Você está em dia" logo depois de uma release**: a CDN do raw.githubusercontent (5 min) e do Pages (10 min) ainda entregava o manifesto anterior; o pedido agora fura o cache (parâmetro `t` + `Cache-Control: no-cache`).
- **Aviso de atualização derrubava o app**: a checagem de ferramentas de compilação esperava um processo na thread principal; o SwiftUI redesenhava a faixa no meio da inicialização e o app caía (`dispatch_once` recursivo). Agora só olha arquivos.
- **Docs — `sudo` na instalação**: a página de instalação e o README explicam que o comando roda sem `sudo` e que o script pede a senha sozinho quando precisa substituir uma cópia do `.pkg` (`sudo curl … | sh` não adianta; `| sudo sh` deixaria o app do root de novo).
- **Instalador (`install.sh`) sobre uma cópia do `.pkg`**: o app instalado pelo `.pkg` pertence ao root, e o script tentava apagá-lo sem `sudo` (só olhava se `/Applications` era gravável), parando em `Permission denied`. Agora confere o dono do bundle e pede a senha só nesse caso; o `--uninstall` tinha o mesmo defeito.
- **Disk X-Ray — caixas pretas no mapa**: pastas com milhares de arquivos minúsculos (`node_modules`, caches, `.git/objects`) deixavam a área deles vazia; agora ela é pintada com a cor do maior deles.
- **Disk X-Ray — caixa azul fora do lugar com zoom**: com arquivos de tamanho idêntico, o layout ampliado podia diferir do calculado (até ~300 px num disco inteiro); empates no squarified agora são decididos sempre igual e a área ampliada tem exatamente a escala do mapa a 1×.
- **iOS Simulators — runtimes órfãos**: o comando para a Recuperação usa o nome real do volume de dados (`Macintosh HD - Data` na instalação padrão, mas pode ser outro).
- **Disk X-Ray — rótulos embolados no mapa**: pastas com um filho só ou dominante (≥ 90%) viram um cabeçalho com o caminho (`Users › alexkads`), no máximo três níveis de título, tamanho alinhado à direita (sai antes de cortar o nome) e caminhos longos cortados no começo para manter a pasta final.
- **Disk X-Ray — contorno da seleção cortado**: o contorno azul era desenhado para fora do bloco e sumia nos blocos colados na borda do mapa; agora fica inteiro por dentro do bloco e da área visível.
- **Avisos no Xcode**: `Invalid Exclude` de `MAC-LIMPO.dmg`/`dmg_staging` (o `.dmg`, sua montagem e o site do MkDocs agora são gerados em `build/`, que existe em todo clone) e captura `weak`/forte de `self` no scan do Disk X-Ray.
- **Disk X-Ray — espaço vazio entre os blocos do mapa**: o recuo das pastas se acumulava a cada nível e a folga/arredondamento valia até para blocos minúsculos, ilhando os arquivos pequenos. Agora o recuo é proporcional (só em pastas grandes e rasas) e folga e cantos só existem em blocos que os comportam.
- **Disk X-Ray — navegação lenta**: a árvore virou um `NSOutlineView` nativo (virtualizado, como o list control do WinDirStat), com ícones de pasta carregados em segundo plano; o destaque por extensão no mapa deixou de varrer milhões de itens a cada movimento do mouse.
- **Disk X-Ray — threads por máquina**: a quantidade de threads e o buffer do scan são decididos pelo hardware e pelo volume (SSD: um por núcleo, 4–16; HD mecânico: 2; rede: 4 com buffer de 64 KiB), em vez de 8 fixo.
- **Versão visível**: o rodapé do popover mostra a versão e o build (`Version 1.3.10 (13)`), lidos do `Info.plist`.
- **Cards girando sem fim (era preciso reabrir o app)**: scans `async` que mediam tamanho com `du` síncrono (Logs, Project Builds, Rust Targets) prendiam as threads do pool cooperativo e travavam os demais. Agora medem fora do pool, atrás do limite global de `du`. Cada categoria também tem prazo (420s): um scan preso libera o card e não bloqueia mais o refresh. Um `du` que estoura o timeout não cai mais numa varredura lenta e sem limite, e um processo que ignora SIGTERM recebe SIGKILL.
- **Rust Targets — "Cleaning Failed" com projeto em Docker**: um `target/` que é ponto de montagem de um volume (`./backend:/app` + volume em `/app/target`) não pode ser removido enquanto o contêiner roda, e a limpeza saía como falha mesmo com o conteúdo apagado — que também ficava fora do total liberado. Agora o `target/` é esvaziado (a pasta fica), os itens vão para a Lixeira, o espaço é medido antes/depois, e o scan indica quando o diretório está montado num contêiner.
- **iOS Simulators — card com GB que não limpava**: o scan somava a pasta inteira de dispositivos, e a limpeza (`simctl erase all`) falhava com qualquer simulador ligado (CoreSimulator 405), sem liberar nada. Agora cada dispositivo tem um destino: indisponível é apagado, desligado é zerado (`erase <udid>`), ligado fica de fora do total e aparece como "in use". O espaço liberado é medido pelo próprio `simctl` antes/depois.
- **Re-scan após limpeza**: limpar uma categoria durante o scan completo reescaneia só aquela categoria, não todas.
- **Docker — volumes de cache de build**: desde a 1.3.5 todo volume nomeado não usado era preservado, inclusive caches reconstruíveis como `cargo-target`, `node-modules` e `next-cache` de projetos compose (um único `cargo-target` chegava a 53 GB, invisível ao Rust Targets por viver dentro do `Docker.raw`). Volumes não usados com esses nomes voltam a ser limpos; bancos, uploads e demais volumes de dados continuam preservados.
- **Pedidos de permissão em loop**: sem Full Disk Access, os scans de System Data, Logs e dos apps em containers (WhatsApp, Teams, Podcasts, apps criativos) abriam um diálogo do macOS por container em `~/Library/Containers` e `~/Library/Group Containers` — centenas deles — e os cards ficavam girando para sempre. Essas áreas agora são puladas sem a permissão, e o System Data informa quantas ficaram de fora.
- **Detecção de Full Disk Access**: passa a sondar o `TCC.db` do usuário; o probe antigo (`Safari/History.db`) não existe em quem nunca abriu o Safari, e o app se achava sem permissão para sempre.

### 🔄 Alterado
- **TikTok LIVE Studio, AI Agents & Test Runs e Azure Tools viraram jobs prontos** (#31): quem tinha algo deles no Mac recebe o job ativo; os nomes antigos continuam valendo no `scan`/`clean` do MCP. O Azure passa a cobrir também os pacotes de extensão do Core Tools e as versões antigas da extensão do VS Code.
- **Cargo Build Cache só aparece com `build-dir` configurado** (#31): o `~/.cargo/build/<hash>` só existe com `build.build-dir = "{cargo-cache-home}/…"`, que não é o padrão do Cargo. Sem essa configuração (no `config.toml` ou em `CARGO_BUILD_BUILD_DIR`) e sem pastas deixadas por ela, a categoria não aparece nem entra no scan.
- **Rust Targets entende worktrees de qualquer ferramenta** (#31): vale a worktree do git de verdade (o `.git` é um arquivo), em qualquer pasta, e não uma lista de nomes de agentes; os targets em `/tmp` de qualquer ferramenta entram com a mesma proteção de uma hora sem build.
- **1.3.26 — versão de teste** da atualização automática: nada muda no app.
- **1.3.27 — segundo teste** da atualização automática, já com o pedido do manifesto furando o cache.
- **Requisito baixou para macOS 26.6+** (Apple silicon), o mínimo do Xcode 27/Swift 6.4 — o app não usa nada exclusivo do macOS 27. O `install.sh` confere versão principal e secundária, aponta a atualização gratuita para quem está no 26.0–26.5 e recusa Macs Intel com uma mensagem clara.

### ⚡️ Desempenho
- **Primeira verificação ~2,5× mais rápida** (88 s → 35 s, mediana, aqui): Rust Targets rodava um `cargo metadata` por `Cargo.toml`, em série (1.240 manifestos, ~85 s). Agora pula os membros de um workspace já resolvido (314 chamadas), roda em paralelo e percorre projetos, pastas ocultas e scratchpads ao mesmo tempo, sem o estrangulamento de I/O do QoS `.utility`.
- **A verificação começa quando o app abre**, não no primeiro clique: quem abre o popover meio minuto depois do login já encontra a lista pronta.
- **Usa todos os núcleos, sem travar a interface**: o tamanho das pastas deixou de chamar o `du` (um processo por pasta) e passou a ser lido no próprio app com `getattrlistbulk`, em várias threads ao mesmo tempo; as buscas de projetos (Rust Targets, Project Builds) percorrem as pastas em paralelo; o Homebrew roda as suas consultas juntas. Nenhum trabalho de disco ou de processo prende mais as threads do Swift que o resto do app usa. Primeira verificação ~25% mais rápida e cerca de 40% mais núcleos ocupados (medição no PR), com a metade do tempo de CPU em processos auxiliares.
- **O shader da barra compila fora da thread principal**, na abertura. `MACLIMPO_MEASURE=<json>` mede abertura, primeira verificação, as categorias mais lentas e os travamentos da thread principal.
- System Data mede os caminhos com `du` em lotes, em vez de um processo por caminho (antes eram mais de mil só nos containers).

### Planejado
- Agendamento automático de limpeza
- Notificações quando espaço está baixo
- Exportação de relatórios de limpeza
- Atalhos de teclado
- Preferências avançadas

## [1.1.0] - 2026-07-04

### ✨ Adicionado
- **Temas**: seletor com **Classic** (visual original), **Cyberpunk** (neon ciano/magenta) e **Matrix** (verde), com glow, tipografia monoespaçada e persistência da escolha.
- **Modo de limpeza agressiva** (opt-in): remove caches grandes porém regeneráveis — modelos de IA on-device do Chrome (~4 GB) e `docker image prune -a`.
- **Diálogo de confirmação** antes de qualquer limpeza, mostrando o espaço estimado.
- Novas coberturas: **Chrome/Chromium multi-profile** (Chrome, Edge, Brave, Arc) incluindo `Service Worker`; categoria **TikTok LIVE Studio**; cache do **antigravity-updater**; leftover do **Wondershare Dr.Fone**.
- Rede de testes unitários (target `MACLIMPOTests`).

### 🔒 Segurança
- Deleções vão para a **Lixeira** (reversível), com fallback para remoção definitiva só quando a Lixeira recusa o caminho.
- `du`/`rm` passam o caminho por **argumento** (sem interpolação em shell): paths com aspas/espaços deixam de quebrar.

### ⚡ Performance
- **Scan paralelo** das categorias usando os núcleos do Mac (medição de tamanho no pool do GCD, sem travar o pool cooperativo).
- **Clean All paralelo** (concorrência limitada), com progresso agregado e resultado somado.
- Correção da medição via `du` que zerava pastas grandes (subcontagem silenciosa).

### 🧹 Refatoração
- `PathBasedCleaningService`: base testada que unificou ~12 serviços baseados em path, com estratégias (item/conteúdo), filtro de idade e alvos "agressivos".
- Remoção de código morto; falhas antes silenciosas passam a registrar log.

### 📦 Build
- `create_installer.sh` mais robusto (`set -euo pipefail`, verificação de codesign/DMG) e versionado a partir do arquivo `VERSION`.

## [1.0.0] - 2025-12-17

### ✨ Adicionado

#### Interface Principal
- Interface moderna no menu bar com design vibrante
- Cards interativos com gradientes coloridos e hover effects
- Visualização de espaço em disco (usado/total)
- Tema adaptável (dark/light mode)
- Animações suaves e micro-interações
- Glassmorphism e efeitos modernos

#### Módulos de Limpeza (11 categorias)
- **Docker**: Limpeza de containers, imagens, volumes e build cache
- **Xcode Cache**: Remoção de DerivedData, Archives e DeviceSupport
- **Node Modules**: Limpeza de node_modules de projetos antigos
- **Homebrew Cache**: Remoção de cache do Homebrew
- **IDE Cache**: Limpeza de cache de IDEs JetBrains (Rider, IntelliJ, etc.)
- **Temp Files**: Remoção de arquivos temporários e cache de apps
- **Terminal Logs**: Limpeza de logs de terminal (zsh, bash)
- **Messaging Apps**: Remoção de cache de WhatsApp, Telegram, Slack
- **Trash**: Esvaziamento da lixeira
- **Large Files**: Identificação e remoção de arquivos grandes (>100MB)
- **Duplicate Files**: Detecção e remoção de arquivos duplicados

#### Disk Map - Visualização Treemap
- Treemap interativo estilo WinDirStat
- Cores por tipo de arquivo (código, documentos, vídeos, imagens, arquivos compactados)
- Navegação hierárquica (zoom in/out)
- Breadcrumb navigation
- Botão "Back" para voltar ao diretório pai
- Janela separada e independente (900x700, redimensionável)
- Scan paralelo com TaskGroup (3-5x mais rápido)
- Progresso em tempo real com contador de diretórios
- Info panel com detalhes ao passar o mouse
- Seleção de diretórios com cards bonitos e gradientes
- Algoritmo squarified para melhor visualização

#### Funcionalidades do Sistema
- Execução discreta no menu bar
- Scan de todas as categorias simultaneamente
- Resultados detalhados pós-limpeza
- Tempo de execução das operações
- Estimativa de espaço recuperável por categoria
- Logging estruturado com níveis (info, warning, error)

#### Documentação
- README.md completo com screenshots e roadmap
- CONTRIBUTING.md com guia detalhado para contribuidores
- CHANGELOG.md para rastreamento de versões
- Comentários em código para funções complexas
- Templates de issues para bugs e features

### 🔧 Técnico

#### Arquitetura
- Arquitetura MVVM (Model-View-ViewModel)
- Protocolo `CleaningService` para extensibilidade
- Componentes SwiftUI reutilizáveis
- Separação clara de responsabilidades

#### Performance
- Scan paralelo de diretórios usando Swift Concurrency (TaskGroup)
- Uso eficiente de `du` para cálculo de tamanho de diretórios
- Renderização otimizada do treemap com Canvas
- Actor para gerenciamento thread-safe de progresso

#### Utilitários
- `FileSystemHelper`: Operações de arquivo e sistema
- `ShellExecutor`: Execução segura de comandos shell
- `TreemapLayout`: Algoritmo squarified para layout do treemap
- `Logger`: Sistema de logging estruturado

### 🐛 Corrigido
- Tratamento de erros em operações de arquivo
- Validação de permissões antes de operações destrutivas
- Proteção contra remoção acidental de arquivos do sistema
- Handling de diretórios vazios no scan

### 🔒 Segurança
- Validação de caminhos antes de remoção
- Proteção contra path traversal
- Confirmação antes de operações destrutivas
- Logging de todas as operações de limpeza

## [0.1.0] - 2025-12-01 (Versão Inicial)

### Adicionado
- Estrutura básica do projeto
- Integração com menu bar
- Primeiros serviços de limpeza (Docker, Xcode)
- Interface básica com SwiftUI

---

## Tipos de Mudanças

- `Adicionado` para novas funcionalidades
- `Modificado` para mudanças em funcionalidades existentes
- `Descontinuado` para funcionalidades que serão removidas
- `Removido` para funcionalidades removidas
- `Corrigido` para correções de bugs
- `Segurança` para vulnerabilidades corrigidas

## Como Manter o Changelog

### Para Contribuidores

Ao criar um Pull Request que adiciona novas funcionalidades ou corrige bugs:

1. Adicione uma entrada na seção `[Unreleased]`
2. Use o tipo de mudança apropriado
3. Descreva a mudança de forma clara e concisa
4. Referencie issues relacionadas quando aplicável

Exemplo:
```markdown
## [Unreleased]

### Adicionado
- Nova categoria de limpeza para cache do VS Code (#123)

### Corrigido
- Crash ao escanear diretórios sem permissão (#124)
```

### Para Mantenedores

Ao criar uma nova release:

1. Mova as entradas de `[Unreleased]` para uma nova seção de versão
2. Adicione a data da release
3. Atualize o link de comparação no final do arquivo
4. Crie uma tag Git com a versão

Exemplo:
```bash
# Atualizar CHANGELOG.md
# Commit das mudanças
git add CHANGELOG.md
git commit -m "chore: release v1.1.0"

# Criar tag
git tag -a v1.1.0 -m "Release v1.1.0"
git push origin v1.1.0
```

---

**Formato baseado em [Keep a Changelog](https://keepachangelog.com/pt-BR/1.0.0/)**
