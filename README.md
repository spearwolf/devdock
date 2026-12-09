# devdock

Dev-Container auf Basis von Ubuntu 26.04 LTS. Er nutzt den Docker-Daemon, den SSH-Agent und das Wayland-Display des Hosts. Host ist Linux oder macOS mit Docker Desktop (siehe [macOS](#macos)).

## Inhalt

| Quelle | Tools |
| --- | --- |
| mise (Image, `config/mise.toml`) | node 26, pnpm 12, go, rust, neovim, tree-sitter, delta, gh, lazygit, lazydocker, atuin, starship, zoxide, fzf, opencode, claude (Claude Code), uv, bun |
| apt | git, git-lfs, curl, jq, bat, mc, tmux, ripgrep, fd, rsync, sshpass, build-essential, wl-clipboard |
| optional, per `install-*` im Container | [Hermes Agent](https://github.com/NousResearch/hermes-agent) (`hermes`, `install-hermes`), [OpenKnowledge](https://openknowledge.ai) (`ok`, `install-openknowledge`) |
| `docker:cli`-Image | docker, docker compose, docker buildx (nur CLI, der Daemon ist der des Hosts) |

Neovim startet mit [nvim-config-next](https://github.com/spearwolf/nvim-config-next), eine andere Config wählt `DEVDOCK_NEOVIM_CONFIG` in `.env` (siehe [Neovim-Config](#neovim-config)). Die Plugins und Mason-Tools sind schon beim Build installiert. Für Playwright-Browser sind die Systembibliotheken vorinstalliert, die Browser selbst nicht (siehe unten).

### Warum Ubuntu

Ubuntu 26.04 LTS ist die Basis aus genau einem Grund: Die Chromium-Binaries, die Playwright herunterlädt, laufen dort ohne Nacharbeit. Andere Gründe gab es nicht. Eine andere, deutlich schlankere Distro als Basis ist deshalb durchaus denkbar, geplant ist ein Wechsel derzeit aber nicht.

## Architektur zur Laufzeit

```mermaid
flowchart LR
  subgraph HOST["Host: Linux oder macOS mit Docker Desktop"]
    direction TB
    CLI(["./devdock"])
    WSA["~/code/foo<br/>Workspace A"]
    WSB["~/code/bar<br/>Workspace B"]
    ENV[".env<br/>Config, landet im Container-Env"]
    SEC["secrets/<br/>systemd-creds · Keychain"]
    RES["Docker-Socket · SSH-Agent"]
    RO["read-only: host.gitconfig · git/ignore<br/>tmux.conf · Wayland · /dev/dri"]
  end

  subgraph VOLS["Docker-Volumes, geteilt von allen Workspaces"]
    direction TB
    HOME[("devdock-home<br/>~/.config · ~/.local · ~/.claude")]
    CACHE[("devdock-cache<br/>~/.cache")]
    ADDONS[("devdock-addons<br/>~/.addons")]
  end

  subgraph PA["Projekt devdock-foo-…"]
    DEVA["dev<br/>devdock:latest<br/>network_mode: host"]
  end

  subgraph PO["Projekt devdock-foo-…-offline"]
    DEVO["dev<br/>Offline-Sandbox<br/>network_mode: none"]
  end

  subgraph PB["Projekt devdock-bar-… mit Tailscale"]
    TS["tailscale<br/>Sidecar"]
    DEVB["dev<br/>im Netz des Sidecars"]
    TSS[("tailscale-state<br/>nur --persistent")]
  end

  CLI -. "compose up / exec" .-> PA & PO & PB

  WSA == "Bind-Mount, gleicher Pfad" ==> DEVA
  WSA == "Bind-Mount" ==> DEVO
  WSB == "Bind-Mount" ==> DEVB

  VOLS --- PA & PO & PB

  ENV -- "env_file" --> DEVA & DEVO & DEVB
  SEC -- "exec -e, nur Shell/tmux/exec" --> DEVA & DEVB
  SEC -- "TS_AUTHKEY" --> TS
  RES --> DEVA & DEVB
  RO --> DEVA & DEVO & DEVB

  TSS --- TS
  TS <-- "Tailnet" --> NET((Internet))
  DEVA <--> NET
```

- **Ein Container pro Workspace.** Jeder Workspace ist ein eigenes Compose-Projekt mit einem `dev`-Container aus dem gemeinsamen Image `devdock:latest`. Der Workspace hängt unter demselben Pfad wie auf dem Host darin. `--offline-sandbox` startet daneben ein zweites Projekt (`…-offline`) für denselben Workspace, ohne Netz, Docker-Socket, SSH-Agent und Secrets aus dem Store (was in `.env` steht, bekommt sie trotzdem).
- **Geteilt wird über drei Volumes.** `devdock-home` (Logins, Shell-History, Neovim, Claude Code), `devdock-cache` und `devdock-addons` hängen in jedem Container. Ein `gh auth login` oder `/login` gilt damit für alle Workspaces. Nur `tailscale-state` gehört einem einzelnen Projekt, ebenso [eigene Volumes](#eigene-volumes-pro-workspace) nach `devdock volumes own`.
- **Netz.** Normal teilt `dev` das Netz des Hosts (`localhost` ist beidseitig derselbe). Mit `devdock tailscale on` hängt `dev` im Netz-Namespace eines Sidecars, die Sandbox hat gar keins.
- **Config und Secrets.** `.env` geht als Variablen in jeden `dev`-Container, Secrets aus `secrets/` nur per `exec -e` an Shell, tmux und `exec`, `TS_AUTHKEY` nur an den Sidecar. Vom Host kommen außerdem read-only die gefilterte Git-Config, tmux-Config und, falls vorhanden, Wayland und GPU. `.env` und `secrets/` selbst sind nie eingebunden und werden verdeckt, falls sie im Workspace liegen (siehe [Secrets](#secrets)).

## Benutzung

```bash
./devdock build              # Image bauen (einmalig bzw. für Updates)
./devdock build --upgrade    # dito, mise-Tools auf die neuesten Versionen
./devdock                    # Container fürs aktuelle Verzeichnis, tmux-Session (= ./devdock tmux)
./devdock -w ~/code/foo      # dito im Workspace ~/code/foo
./devdock shell              # Login-Shell statt tmux
./devdock exec pnpm test     # einzelnes Kommando
./devdock up                 # Container im Hintergrund starten, ohne sich anzuhängen
./devdock down               # Container des Workspaces stoppen und entfernen
./devdock ps                 # Container des Workspaces (docker compose ps)
./devdock logs -f            # deren Logs: Entrypoint, ok-autostart, Tailscale
./devdock config             # zusammengesetzte Compose-Config samt aller Overlays
./devdock status             # Image und alle devdock-Container: online/offline
./devdock ports              # erreichbare Server aller laufenden Workspaces
./devdock volumes own home   # Clean Room: eigenes Home statt devdock-home (siehe Eigene Volumes)
./devdock tailscale on       # Workspace ins Tailnet (siehe Tailscale)
./devdock --offline-sandbox  # zweiter Container ohne Internet, neben dem normalen (siehe Offline-Sandbox)
./devdock secret set GH_TOKEN # Token verschlüsselt ablegen statt in .env (siehe Secrets)
./devdock destroy            # alle devdock-Container und das Image löschen (fragt nach)
./devdock --help             # alle Kommandos mit Beispielen und Cheat Sheet (englisch)
```

`status` und `destroy` sehen alle Workspaces, nicht nur den aktuellen. `status` markiert Container, die nach einem `build` noch auf dem alten Image laufen, Offline-Sandboxes und Container mit eigenen Volumes (»eigen: home cache«). Ein laufender Container wird im Betrieb nicht ersetzt: Weitere Aufrufe von `./devdock`, `up`, `shell` oder `exec` hängen sich an ihn an und weisen darauf hin, dass er noch auf dem alten Image läuft. Das neue Image übernimmt er erst nach `./devdock down` und dem nächsten Start. Ein angehaltener Container dagegen startet gleich mit dem neuen Image, denn Compose erstellt ihn bei geänderter Image-ID neu. `destroy` muss vor dem Image alle Container entfernen, auch laufende, sonst verweigert Docker das Löschen. Die Volumes bleiben dabei stehen, `destroy --volumes` nimmt auch sie mit (also das Home samt gh- und Claude-Login und Shell-History, die eigenen Volumes einzelner Workspaces, die Caches und die optionalen Tools). `-y` (`--yes`) überspringt die Rückfrage.

Ob dem Image Änderungen aus dem Repo fehlen, erkennt `devdock` selbst. Der Build trägt für jede Datei, die er ins Image kopiert (`Dockerfile`, die Dateien aus `config/`, die Scripts aus `bin/`), einen Hash ins Label `devdock.sources` ein. Passt einer nicht mehr zum Repo, etwa nach einem `git pull`, nennen `./devdock status` und jeder Start (`./devdock`, `up`, `shell`, `exec`) die geänderten Dateien und dass ein `./devdock build` fällig ist. Ausnahme ist `config/starship.toml`: Sie ist nur die Vorlage für ein neues Home-Volume, ein Build änderte an `~/.config/starship.toml` nichts. Bei ihr steht stattdessen, wie man die neue Fassung ins Volume übernimmt. Ein Image ohne das Label stammt aus einer älteren devdock-Version, sein Stand ist unbekannt. Nicht abgedeckt sind Änderungen außerhalb des Repos: ein neues Ubuntu-Basis-Image, neue `latest`-Versionen der mise-Tools (dafür `build --upgrade`) und neue Commits in der Neovim-Config. Welche Dateien zählen, steht in `image_sources` in `devdock`; `tests/image-sources.sh` prüft, dass die Liste zu den `COPY`-Zeilen im `Dockerfile` passt.

Wer `devdock` in den `PATH` verlinkt (`ln -s $PWD/devdock ~/.local/bin/`), kann es aus jedem Projekt heraus aufrufen.

Der Workspace liegt im Container unter **demselben Pfad** wie auf dem Host. Dadurch funktionieren Bind-Mounts, die man von drinnen an den Host-Daemon schickt (`docker run -v $PWD:/src …`). Für jeden Workspace gibt es einen eigenen Container. Das Image `devdock:latest` und die Volumes `devdock-home` (das bleibende Home, siehe unten), `devdock-cache` (`~/.cache`: pnpm-Store, Go-Cache, Playwright-Browser) und `devdock-addons` (`~/.addons`: optionale Tools samt Daten, siehe unten) teilen sich alle.

## Home-Volume

`devdock-home` hält, was vom Home bleiben soll, je Pfad in einem eigenen Unterverzeichnis (Compose: `volume.subpath`):

| Pfad | Unterverzeichnis | Inhalt, unter anderem |
| --- | --- | --- |
| `~/.config` | `config` | gh-Login, Starship, Neovim-Config, eigene mise-Tools, `~/.ssh` |
| `~/.local` | `local` | Shell-History (atuin), Neovim-Plugins und Mason-Tools, `~/.local/bin` |
| `~/.claude` | `claude` | Login, Settings und Verlauf von Claude Code |

Was der Build selbst in `~/.config` und `~/.local` anlegt (Neovim-Config samt Plugins und Mason-Tools, den pnpm-Store-Pfad), verdeckt das Volume. Das Image hält es deshalb unter `/opt/devdock/skel` bereit, und `devdock-entrypoint` kopiert beim Container-Start jeden Eintrag (`.config/nvim`, `.local/share/nvim`, …), der im Volume noch ganz fehlt. Danach gehört er dem Volume: Ein Rebuild ändert ihn nicht mehr, ein `git pull` in `~/.config/nvim` bleibt. Zurück auf den Stand des Images geht es mit `rm -rf ~/.config/nvim ~/.local/share/nvim` und einem neuen Container (`./devdock down`, dann `./devdock`). `~/.ssh` ist im Image ein Symlink auf `~/.config/ssh`, das `devdock-entrypoint` mit `0700` anlegt. So bleiben `known_hosts` und eine eigene `~/.ssh/config` über `./devdock down` hinweg erhalten und gelten für alle Workspaces. Keys gehören nicht dorthin, die kommen über den Agent des Hosts (siehe unten). Auf demselben Weg landet `config/starship.toml` als `~/.config/starship.toml` im Volume und ist dort frei editierbar; spätere Änderungen im Repo erreichen sie nicht mehr.

Die Tools aus `config/mise.toml` gehören dagegen dem Image. mise installiert sie in seine System-Ebene (`/etc/mise/config.toml`, `/usr/local/share/mise`), die das Volume nicht verdeckt, und jeder Rebuild bringt neue Versionen mit. `~/.config/mise/config.toml` gilt zusätzlich und ist für eigene Tools da (`mise use -g …`). Die landen wie die Versionen, die ein Projekt pinnt, in `~/.local/share/mise` und überleben damit `./devdock down`, für alle Workspaces. Eine Kopie von `config/mise.toml` gehört nicht dorthin: Sie bliebe nach einem Rebuild auf dem alten Stand, und mise installierte die alten Versionen nebenher ins Volume.

Docker verweigert einen subpath-Mount, dessen Verzeichnis fehlt. `./devdock` legt das Volume deshalb selbst an, gleich samt Unterverzeichnissen. Gibt es dabei noch die Volumes des alten Layouts (`devdock-gh`, `devdock-claude`, `devdock-atuin`), übernimmt es deren Inhalt und lässt sie stehen; gelöscht werden sie von Hand. Ist eines davon noch in einem laufenden Container eingebunden, bricht es ab, bis der gestoppt ist.

### Eigene Volumes pro Workspace

`devdock volumes own NAME...` gibt dem Workspace einen Clean Room: Statt der geteilten Volumes `devdock-home`, `devdock-cache` und `devdock-addons` bekommt er für jeden genannten Namen (`home`, `cache`, `addons`) ein eigenes Volume `<projekt>-NAME`.

- **`home`** startet frisch auf dem Stand des Images (Neovim, Starship, aus `/opt/devdock/skel`), ohne gh- und Claude-Login, Shell-History, eigene mise-Tools und Git-Config der anderen Workspaces. Logins braucht es darin einmal neu (`gh auth login`, `/login`), oder sie kommen als Tokens aus dem [Secret-Store](#secrets), den jeder Workspace bekommt.
- **`cache`** beginnt leer: pnpm-Store, Go-Cache und Playwright-Browser lädt der Workspace selbst.
- **`addons`** beginnt ohne optionale Tools; `install-hermes` und Co. installieren dann nur für diesen Workspace.

Die Offline-Sandbox desselben Workspaces benutzt dieselben eigenen Volumes. `devdock volumes shared NAME...` schaltet zurück, `devdock volumes` zeigt, was gilt. Gespeichert wird das in `.devdock/own-volumes` im Workspace, ein Name pro Zeile. Wirksam wird ein Wechsel beim nächsten `./devdock`, das einen laufenden Container dafür neu erstellt (laufende tmux-Sessions enden).

Ein eigenes Volume bleibt nach `shared` stehen und kommt beim nächsten `own` unverändert zurück. Weg ist es erst mit `docker volume rm <projekt>-NAME` (der Name steht in der Meldung von `shared`) oder `destroy --volumes`. Ein Neuanfang im Clean Room ist also `./devdock down`, `docker volume rm <projekt>-home`, `./devdock`.

## Eigene Shell-Scripts pro Workspace

`devdock-entrypoint` legt im Workspace `.devdock/bashrc.d/` an; ist `.devdock/` dabei neu, kommt ein `.gitignore` mit `*` hinein. Die interaktive Shell sourct alle Dateien darin in Namensreihenfolge, und zwar zuletzt, nach mise, Starship und atuin. So können die Scripts deren Aliase und Einstellungen überschreiben. Ein neues Script greift ab der nächsten Shell.

## Was vom Host kommt

`./devdock` prüft beim Start, was vorhanden ist, und hängt dafür das passende Overlay an:

| Overlay | Bedingung | Wirkung |
| --- | --- | --- |
| `compose.yml` | immer | Workspace, Volumes, Host-Netz, `/etc/localtime` |
| `compose.docker.yml` | immer, außer in der Offline-Sandbox | Docker-Socket (GID per `group_add`) |
| `compose.offline.yml` | `--offline-sandbox` | kein Netz außer dem eigenen Loopback (siehe [Offline-Sandbox](#offline-sandbox)) |
| `compose.ssh.yml` | ein Agent antwortet (`SSH_AUTH_SOCK` oder unter Linux der eigene), nicht in der Offline-Sandbox | nur der Agent-Socket, nicht das `~/.ssh` des Hosts, keine Keys |
| `compose.wayland.yml` | `WAYLAND_DISPLAY` gesetzt | Wayland-Socket, Toolkit-Variablen für Wayland |
| `compose.gpu.yml` | Wayland + `/dev/dri` vorhanden | Render-Nodes samt video/render-Gruppe |
| `compose.tmux.yml` | `~/.config/tmux/tmux.conf` oder `~/.tmux.conf` | tmux-Config, read-only |
| `compose.gitconfig.yml` | `git` auf dem Host vorhanden | gefilterte Host-Git-Config, read-only (siehe [Git und gh](#git-und-gh)) |
| `compose.git-ignore.yml` | zusätzlich `~/.config/git/ignore` vorhanden | globale ignore-Liste, read-only |
| `compose.tailscale.yml` | `<workspace>/.devdock/tailscale` vorhanden, nicht in der Offline-Sandbox | eigenes Netz mit Tailscale-Sidecar statt Host-Netz (siehe [Tailscale](#tailscale)) |
| `compose.tailscale-state.yml` | dort zusätzlich die Zeile `persistent` | dauerhafte Tailnet-Identität im Volume statt ephemeral |
| `.devdock/<projekt>.mask.yml` (generiert) | `.env` oder `secrets/` liegen im Workspace | verdeckt beide im Container (siehe [Secrets](#im-container-verdeckt)) |
| `.devdock/<projekt>.git.yml` (generiert) | Workspace ist ein verlinkter Worktree (oder ein Clone mit `--separate-git-dir`) | das `.git` des Haupt-Clones, teils read-only (siehe [Worktree als Workspace](#worktree-als-workspace)) |

Bei einem Start ohne Wayland, etwa per SSH auf einem Server, fällt das GUI-Overlay einfach weg.

Der Container-User heißt immer `devel` (Home: `/home/devel`), bekommt beim Build aber UID und GID des Host-Users. Ein Image gehört deshalb zu einem Host-User.

## macOS

Auf dem Mac läuft devdock mit Docker Desktop. Zwei Dinge braucht es dafür:

- **Bash 4 oder neuer.** macOS bringt nur Bash 3.2 mit; `brew install bash` genügt, `devdock` sucht sich die Bash über den `PATH`. Mit 3.2 bricht es gleich am Anfang mit einem Hinweis ab.
- **Das Host-Netz von Docker Desktop:** Settings → Resources → Network → „Enable host networking“, dann „Apply & restart“. Erst damit meint `localhost` im Container den Mac, und Dev-Server im Container sind auf dem Mac unter `localhost` erreichbar. Ohne die Einstellung kommt der Container zwar ins Internet, `localhost` endet aber in der VM von Docker Desktop. `./devdock` liest die Einstellung aus `~/Library/Group Containers/group.com.docker/settings-store.json` und weist beim Start darauf hin, wenn sie aus ist.

Container laufen bei Docker Desktop in einer Linux-VM, und ein Bind-Mount nimmt seine Quelle von dort. Deshalb unterscheidet sich einiges vom Linux-Host:

- **Docker-Socket:** `/var/run/docker.sock` steht in der VM für den Socket des Daemons, auch wenn der Mac keinen unter diesem Pfad hat (`DOCKER_HOST` spielt keine Rolle). Er gehört `root:root` mit `0660`, `devel` bekommt deshalb die Gruppe 0.
- **SSH-Agent:** Den launchd-Socket aus `SSH_AUTH_SOCK` kann Docker Desktop nicht einbinden. Stattdessen reicht es den Agent des Macs unter `/run/host-services/ssh-auth.sock` durch, auch der braucht die Gruppe 0 (sie kommt mit `compose.docker.yml`).
- **Wayland und GPU** gibt es nicht, die Overlays fallen weg. Playwright läuft headless.
- **Workspaces** müssen in einem Verzeichnis liegen, das Docker Desktop freigibt (Settings → Resources → File sharing; `/Users`, `/tmp`, `/private` und `/var/folders` sind es ab Werk).
- **UID und GID** kommen wie unter Linux vom Host, auf dem Mac meist 501 und 20 (`staff`). In Ubuntu ist 20 schon die Gruppe `dialout`, `devel` bekommt sie als primäre Gruppe. Die Dateirechte im Workspace regelt ohnehin Docker Desktop.
- Das Image wird für die Architektur des Macs gebaut, auf Apple Silicon also für arm64.

Tailscale (`devdock tailscale on`) läuft auch mit Docker Desktop: Der Sidecar startet und gibt seine Login-URL aus, publizierte Ports sind auf dem Mac unter `127.0.0.1` erreichbar, und `host.docker.internal` führt zum Mac.

## Playwright mit Fenster

```bash
pnpm exec playwright install chromium   # Browser passend zur Projektversion, landet im cache-Volume
```

Headed Chromium (`headless: false`) erkennt Wayland selbst und braucht dafür kein Flag; getestet mit Chromium 156. Im Container gibt es kein X11, ein Fallback darauf ist also ausgeschlossen.

## Git und gh

Der Container sieht die Git-Config in zwei Ebenen. Kein Verzeichnis des Hosts ist dafür im Container beschreibbar:

1. **Host-Ebene, read-only:** devdock nimmt die globale Git-Config des Hosts, und zwar nur die übertragbaren Teile: user.name/email, Aliase, delta, pull/push/merge/diff-Einstellungen, `url.*.insteadOf`, den gh-Credential-Helper und Ähnliches. Signing (`commit.gpgsign`, `user.signingkey`, `gpg.*`), Includes, Host-Pfade und `core.editor` fliegen raus. Die gefilterte Fassung wird bei jedem Start neu nach `.devdock/host.gitconfig` im Config-Verzeichnis geschrieben (das devdock-Verzeichnis oder `$DEVDOCK_CONFIG`, siehe [Umgebungsvariablen](#umgebungsvariablen)). Eingebunden wird nur diese eine Datei, read-only unter `/opt/devdock/host.gitconfig`. Sie ist die System-Ebene (`GIT_CONFIG_SYSTEM`). Gibt es `~/.config/git/ignore` auf dem Host, hängt die Datei read-only unter `/opt/devdock/git-ignore`, und die Host-Ebene setzt `core.excludesFile` darauf.
2. **Container-Ebene, beschreibbar:** `~/.config/git/config` im Volume `devdock-home` ist die globale Ebene (`GIT_CONFIG_GLOBAL`) und gilt für alle Workspaces. `git config --global` und `gh auth setup-git` schreiben hinein. Was dort steht, schlägt die Host-Ebene. `git config --list --show-origin` zeigt, woher ein Wert kommt.

Früher konnte eine `./gitconfig` im Config-Verzeichnis read/write eingebunden werden, und zwar samt dem ganzen Verzeichnis. Liegt noch eine dort, übernimmt `./devdock` sie beim nächsten Start einmalig nach `~/.config/git/config` im Volume (sofern dort noch keine liegt) und benennt sie in `gitconfig.migrated` um.

### Worktree als Workspace

In einem verlinkten Worktree ist `.git` eine Datei, die mit absolutem Pfad in das `.git` des Haupt-Clones zeigt (`gitdir: <clone>/.git/worktrees/<name>`). Weil der Haupt-Clone außerhalb des Workspace liegt, sähe der Container kein Git-Repo. Ist der Workspace das Toplevel eines solchen Worktrees, bindet `./devdock` das gemeinsame Git-Verzeichnis per generiertem Overlay unter demselben Pfad ein:

- **beschreibbar:** Objects, Refs, Logs und der eigene Eintrag `worktrees/<name>` (HEAD, Index). Commits, Branches und `git fetch` funktionieren.
- **read-only:** `hooks/` und `config`, die Git auf dem Host ausführt bzw. liest, sowie `worktrees/` außer dem eigenen Eintrag. Mit `extensions.worktreeConfig` kommt die eigene `config.worktree` dazu.

Der Schutz von `worktrees/` ist kein Selbstzweck. Im Container fehlen die Pfade der anderen Worktrees, und `git worktree prune` hielte sie deshalb für verwaist und löschte ihre Einträge; auf dem Host wären sie danach kaputt. Read-only scheitert `prune` an genau diesen Einträgen. Dieselbe Grenze hat ihren Preis: `git worktree add` geht im Container nicht, und `git gc` meldet einen Fehler beim Reflog der fremden Worktrees, räumt aber sonst auf. `tests/worktree.sh` prüft das in der Offline-Sandbox.

Die Grenze schützt den Haupt-Clone, nicht den Worktree selbst. Dessen `.git`-Datei liegt im Workspace und ist beschreibbar wie jedes andere `.git` darin; ein Git-Aufruf auf dem Host in diesem Worktree vertraut also dem, was der Container dort hinterlassen hat. Und wie überall gilt: Mit dem Docker-Socket kommt Code im Container ohnehin an jeden Pfad des Hosts.

`delta` ist installiert, damit `core.pager` und `interactive.diffFilter` funktionieren. `gh` liegt zusätzlich unter `/usr/bin/gh`, weil der Credential-Helper diesen festen Pfad aufruft. Die Anmeldung läuft entweder über `GH_TOKEN` im [Secret-Store](#secrets) (`./devdock secret set GH_TOKEN`) oder einmalig über `gh auth login` im Container (das Token landet dann in `~/.config/gh` im Volume `devdock-home`).

Claude Code (`claude`) kommt ebenfalls über mise. Angemeldet wird einmalig mit `/login` im Container. Ohne Login im Container geht es über den [Secret-Store](#secrets): `claude setup-token` auf dem Host erzeugt ein langlebiges OAuth-Token für die eigene Subscription, `./devdock secret set CLAUDE_CODE_OAUTH_TOKEN` legt es ab. Alternativ rechnet `ANTHROPIC_API_KEY` über die API ab; ist er gesetzt, gewinnt er gegen das Token. `CLAUDE_CONFIG_DIR` zeigt auf `~/.claude`, damit auch die `.claude.json` im Volume `devdock-home` landet und nicht im flüchtigen Home. Der eingebaute Auto-Updater ist abgeschaltet (`DISABLE_AUTOUPDATER=1`), neue Versionen bringt `./devdock build --upgrade` wie bei allen mise-Tools.

## Optionale Tools

Große oder selten gebrauchte Tools sind nicht im Image. Jedes hat ein `install-*`-Script, das es im Container ins Volume `devdock-addons` installiert. Weil alle Workspaces das Volume teilen, wird nur einmal installiert. Jedes Tool bekommt ein eigenes Unterverzeichnis in `~/.addons`, und die Pfade, die es selbst erwartet (`~/.hermes`, `~/.ok`), sind im Image als Symlinks dorthin angelegt. Die Befehle bringt das Image als Launcher mit; ohne Installation melden sie nur, welches `install-*` fehlt. Zurückgesetzt wird ein einzelnes Tool mit `rm -rf ~/.addons/<tool>`, `docker volume rm devdock-addons` nimmt alle mit.

### Hermes Agent

[Hermes Agent](https://hermes-agent.nousresearch.com) ist nicht im Image. Er braucht rund 3 GB und eine lange Installation, deshalb bleibt er optional: `install-hermes` im Container ruft den offiziellen Installer auf (ohne den Computer-Use-Treiber, der im Container nichts steuern könnte). Weitere Optionen reicht das Script an den Installer durch, etwa `install-hermes --skip-browser`. Hermes verwaltet sich selbst: Checkout, eigenes Python, Node, Chromium und ffmpeg liegen zusammen mit Config, `.env`, Sessions, Memories und Skills in `~/.hermes`. Das ganze Verzeichnis liegt deshalb im Volume (`~/.addons/hermes`).

Ist Hermes schon da, verweist `install-hermes` auf `hermes update`, das ihn im Volume aktualisiert; ein Rebuild ändert an der installierten Version nichts. Launcher gibt es für `hermes`, `hermes-acp` und `hermes-agent`. Eingerichtet wird einmalig mit `hermes setup` (Provider, API-Key), der Key landet in `~/.hermes/.env` im Volume. Das Messaging-Gateway lässt sich nicht als Dienst installieren (`hermes gateway install` braucht systemd), läuft aber mit `hermes gateway run` im Vordergrund, etwa in einem eigenen tmux-Fenster.

### OpenKnowledge

[OpenKnowledge](https://openknowledge.ai) ist ein Markdown-Editor für Wissensbasen, in dem Menschen und Agenten an denselben Dateien arbeiten. `install-openknowledge` installiert das npm-Paket `@inkeep/open-knowledge` mit eigenem Prefix nach `~/.addons/openknowledge/npm`; ein gewöhnliches `npm install -g` landete in der Node-Installation von mise und wäre mit dem Container weg. Erneut aufgerufen aktualisiert es, mit Argument auf eine bestimmte Version (`install-openknowledge 0.85.0`). Die globalen Daten (`~/.ok`: Config, Skills, Logs) liegen in `~/.addons/openknowledge/home`.

Der Launcher `ok` (auch `open-knowledge`) startet immer mit dem globalen Node aus `config/mise.toml`. Der `node`-Shim nähme sonst das Node, das ein Projekt im aktuellen Verzeichnis pinnt, und OpenKnowledge braucht mindestens Node 24.

Den MCP-Server startet die `.mcp.json`, die `ok init` ins Projekt schreibt. Ihr Script probiert nacheinander die macOS-App, das Linux-Paket unter `/opt/OpenKnowledge` und zuletzt `npx -y @inkeep/open-knowledge@latest`. Das Image legt dort, wo das Linux-Paket erwartet wird (`/opt/OpenKnowledge/resources/cli/bin/ok.sh`), einen Symlink auf den Launcher an. So nutzen Claude Code, Codex und OpenCode die mit `install-openknowledge` installierte Version, ohne die `.mcp.json` des Projekts anzufassen; auf macOS funktioniert sie unverändert. npx holte sonst bei jedem Start übers Netz die neueste Version, die von der des `ok`-Servers abweichen kann. Ist OpenKnowledge nicht installiert, bricht der MCP-Start mit dem Hinweis auf `install-openknowledge` ab, statt auf npx auszuweichen.

Die Web-App startet im Projekt mit `ok init` und `ok start --no-open-browser` (im Container gibt es keinen Browser, den `ok` öffnen könnte). Durch das Host-Netz ist sie direkt im Browser des Hosts erreichbar, in einem Tailscale-Workspace unter der URL, die `ok-autostart` nennt.

Dort kommt der Host über die Loopback-Weiterleitung des Sidecars: Die Verbindung stammt nicht vom Loopback, und Host und Origin tragen die Bridge-IP (bzw. `localhost` bei publizierten Ports). Solche Anfragen lehnt OpenKnowledge mit 403 ab. `ok-autostart` startet die Server deshalb im Tailscale-Workspace mit `OK_ALLOW_EXTERNAL=1` und setzt die URL aus `devdock-net url` per `OK_EXTERNAL_URL` auf die Host-/Origin-Allowlist. Der Server hat keine Authentifizierung; erreichbar ist er trotzdem nur über die Bridge und publizierte Ports, nicht übers Tailnet. Ein von Hand gestartetes `ok start` bekommt diese Variablen nicht und antwortet dem Host weiter mit 403.

#### Autostart mit dem Container

```bash
ok activate          # Projekt eintragen und Server starten, Port: der erste freie ab 4700
ok activate 4711     # dito auf festem Port, ändert auch den Port eines eingetragenen Projekts
ok deactivate        # Projekt austragen und Server anhalten
ok-autostart         # eingetragene Projekte mit URL und Zustand
```

`ok activate` sucht vom aktuellen Verzeichnis aufwärts bis zum Workspace das nächste Projekt mit `.ok/config.yml` und trägt es in `<workspace>/.devdock/ok-autostart` ein: eine Zeile pro Projekt, Port und Pfad relativ zum Workspace. Ein Workspace kann mehrere Projekte haben, auch verschachtelte. Beim Container-Start startet `devdock-entrypoint` alle eingetragenen Server mit `ok start --no-open-browser --idle-shutdown off --port …`; ohne `--idle-shutdown off` beendete sich ein Server nach 30 Minuten ohne offenen Tab. Legt `ok activate` das Verzeichnis `.devdock/` an, schreibt es ein `.gitignore` mit `*` hinein, damit es nicht in `git status` auftaucht.

Die Registry liegt bewusst nicht in `<workspace>/.ok/config.yml`: Diese Datei macht den ganzen Workspace zum OpenKnowledge-Projekt, und `ok` in einem Unterverzeichnis ohne eigenes `.ok/` würde dann den ganzen Workspace als Projekt starten. Den Port setzt `ok-autostart` per `--port` und nicht über die Variable `PORT`, die auch Vite und andere Dev-Server lesen. Weil alle Container im Host-Netz laufen, muss der Port über alle Workspaces hinweg frei sein. `ok activate` prüft das für die laufenden Container; ein gestoppter Container, der denselben Port eingetragen hat, fällt erst bei seinem nächsten Start auf (`Port … ist belegt` in `devdock logs`).

Die interaktive Shell zeigt beim Start, welche Server auf welchem Port laufen. In tmux erscheint das nur im ersten Pane einer neuen Session. Die Ausgabe der Server landet in `$XDG_RUNTIME_DIR/ok-autostart/<port>.log`, Meldungen vom Container-Start in `devdock logs`.

Der Entrypoint bleibt als Elternprozess stehen, damit er die Server beim Stoppen des Containers per SIGTERM anhält (`stop_grace_period: 30s`). Ohne das bliebe nach dem SIGKILL von Docker `.ok/local/server.lock` mit der PID des Servers im Projekt liegen. Im nächsten Container gehört diese PID womöglich einem anderen Prozess: `ok start` hielte das Lock dann für aktiv, und `ok stop` beendete den fremden Prozess. Aus demselben Grund entfernt `ok-autostart` beim Container-Start ein Lock, auf dessen Port nichts lauscht, und hält nur Server an, die es selbst gestartet hat. `activate` und `deactivate` sind Unterbefehle des Launchers `ok` und keine von OpenKnowledge. Bekäme OpenKnowledge eigene Befehle mit diesen Namen, wären sie hinter dem Launcher versteckt; `ok-autostart activate` funktioniert in jedem Fall.

## Tailscale

Ein Workspace kann ins Tailnet, ohne dass der Host Tailscale bekommt. `devdock tailscale on` stellt ihn auf ein eigenes Netz um: Neben `dev` läuft dann ein Sidecar mit dem offiziellen Image `tailscale/tailscale`, und `dev` teilt dessen Netz-Namespace statt des Host-Netzes. Tailnet-Maschinen sind aus dem Container direkt erreichbar, auch per MagicDNS-Namen und mit Clients ohne Proxy-Unterstützung (`ssh`, `psql`, Go-Binaries). `NET_ADMIN` und `/dev/net/tun` bekommt nur der Sidecar, und beides wirkt nur in seinem Namespace.

```bash
devdock tailscale on 5173 4700   # einschalten, Ports auf localhost des Hosts publizieren
devdock                          # erstellt den Container im neuen Netz
devdock tailscale login          # Login-URL zeigen (entfällt mit TS_AUTHKEY)
devdock tailscale status         # beliebige tailscale-Kommandos im Sidecar
devdock ports                    # wo welcher Server von außen erreichbar ist
devdock tailscale off            # zurück ins Host-Netz
```

`on` und `off` ändern nur `<workspace>/.devdock/tailscale` (ein Port pro Zeile, `#` für Kommentare, von Hand editierbar). Wirksam wird das beim nächsten `devdock`, das den Container dafür neu erstellt; laufende tmux-Sessions enden dabei. `on` mit Ports ersetzt die Liste, ohne Ports bleibt sie.

Jeder Workspace ist ein eigener Node namens `devdock-<workspace>` (auf 63 Zeichen gekürzt). Bis zum Login wartet der Sidecar (`TS_BOOT_TIMEOUT`); `dev` erreicht bis dahin das Internet, aber nicht das Tailnet. Mit `TS_AUTHKEY` im [Secret-Store](#secrets) (oder in `.env`) meldet sich ein Workspace ohne Login-URL an; weil der Key für alle Workspaces gilt, muss der Key *reusable* sein. Er landet nur im Sidecar, nicht im Environment von `dev`. Auth-Keys darf allerdings nur erzeugen, wer im Tailnet eine Admin-Rolle hat.

Per Default ist der Node **ephemeral**: `tailscaled` hält seinen Zustand im Speicher, meldet sich beim Anhalten selbst ab, und Tailscale entfernt ihn spätestens eine Stunde, nachdem er offline gegangen ist. Im Tailnet bleibt so nichts zurück, auch ohne Admin-Rechte. Dafür braucht jeder neue Container (nach `devdock down`, Reboot oder Image-Update) einen neuen Login. Startet ein Workspace, bevor sein alter Node verschwunden ist, hängt Tailscale an den Namen ein Suffix an.

`devdock tailscale on --persistent` macht die Identität dauerhaft: Sie liegt dann im Volume `<projekt>_tailscale-state` und übersteht `devdock down` und `devdock tailscale off`; `on --ephemeral` schaltet zurück. `devdock tailscale forget` meldet den Node ab und löscht das Volume, `destroy --volumes` meldet die Nodes ebenfalls erst ab; `devdock tailscale logout` meldet ab und lässt das Volume stehen. Abmelden heißt bei einem dauerhaften Node nur, dass sein Login verfällt: Der Eintrag bleibt im Tailnet stehen, bis ein Admin ihn entfernt. Sofort verschwinden nur ephemeral Nodes. Ohne Admin-Rechte hinterlässt deshalb allein der Default keine Spuren. Abgemeldet wird jeweils bei angehaltenem Workspace mit einem kurzlebigen `tailscaled`: `containerboot` im Sidecar beendet sich, sobald der Node den Zustand „Running“ verlässt, und bräche einen Logout von innen ab, bevor der Server ihn bestätigt. Aus demselben Grund beendet `devdock tailscale down` den Sidecar samt Netz von `dev`; vorübergehend raus geht es mit `devdock tailscale off` oder `devdock down`. Verschwindet das Volume ohne Abmelden (`docker volume rm`), bleibt der Login des Nodes gültig, bis sein Key abläuft, obwohl niemand ihn mehr benutzen kann.

Der Node ist im Tailnet auch erreichbar: Server in `dev`, die auf `0.0.0.0` lauschen (`vite --host`, Debugger, Datenbanken), sieht jeder Peer, den die ACLs des Tailnets durchlassen, bei der Default-ACL also alle. Server auf `127.0.0.1` bleiben dem Tailnet verborgen, die Weiterleitung gilt nur für die Bridge. Wer nur hinausgreifen will, setzt `TS_EXTRA_ARGS=--shields-up` in `.env`; dann nimmt der Node keine eingehenden Verbindungen an, auch kein `tailscale ssh` und `serve`.

Der Preis ist `localhost`:

| Richtung | Host-Netz | Tailscale-Workspace |
| --- | --- | --- |
| Host → Server im Container | `localhost:PORT` | `localhost:PORT` für publizierte Ports, sonst die Bridge-IP (`devdock ports`) |
| Container → Dienst auf dem Host | `localhost:PORT` | `host.docker.internal:PORT` |
| Container → per `docker run -p` gestarteter Dienst | `localhost:PORT` | `host.docker.internal:PORT` |

Server, die nur auf `127.0.0.1` lauschen (Vite, Next und viele andere per Default), sind trotzdem erreichbar: Der Sidecar leitet neue TCP-Verbindungen von seinem Bridge-Interface auf den Loopback weiter (`iptables-nft … DNAT --to-destination 127.0.0.1` samt `route_localnet`, nur in seinem Namespace). Die Weiterleitung kennt nur IPv4, deshalb ist IPv6 im Tailscale-Workspace aus: Node bindet `localhost` sonst an `[::1]`, und den erreicht von außen nichts. Damit fehlt auch die IPv6-Adresse im Tailnet. Die Shell nennt beim Start Node-Name, Tailnet-IP und Bridge-IP, `ok-autostart` die URL, unter der der Host OpenKnowledge erreicht. Weil jeder Tailscale-Workspace ein eigenes Netz hat, dürfen dort zwei Workspaces denselben Port benutzen, solange er nicht publiziert ist.

`dev` hängt am Namespace des Sidecars. Wird der Sidecar allein neu gestartet (`docker restart`), verliert `dev` sein Netz; dann hilft `devdock down` und `devdock`. Fehlt auf dem Host `/dev/net/tun` (Kernel-Modul `tun`), startet der Workspace nicht, bis `devdock tailscale off` ihn zurückstellt.

## Offline-Sandbox

`devdock --offline-sandbox` startet für den Workspace einen zweiten Container, der nichts außerhalb seiner selbst erreicht: kein Internet, kein DNS, keine Dienste des Hosts. Geeignet ist er für Code, der nicht nach Hause telefonieren soll, für fremde Dependencies und Install-Scripts oder zum Testen, wie sich ein Tool ohne Netz verhält.

```bash
devdock --offline-sandbox                     # Sandbox starten, eigene tmux-Session
devdock --offline-sandbox exec pnpm test      # einzelnes Kommando ohne Netz
devdock --offline-sandbox down                # Sandbox entfernen, der normale Container läuft weiter
```

Die Option gilt für alle Workspace-Kommandos (`shell`, `exec`, `up`, `down`, `logs`, `config`, …). Die Sandbox ist ein eigenes Compose-Projekt (`<projekt>-offline`) aus demselben Image, mit demselben Workspace und denselben Volumes, also auch mit gh- und Claude-Login, Caches und optionalen Tools. Sie läuft neben dem normalen Container, keiner der beiden ersetzt oder beendet den anderen.

Abgeschottet wird im Kernel: `network_mode: none` gibt dem Container nur sein eigenes Loopback. `localhost` funktioniert darin, Dev-Server und Tests gegen `localhost:PORT` laufen also, nur vom Host aus erreicht sie niemand (`devdock ports` sagt das auch). Damit nichts am fehlenden Netz vorbeiführt, fehlen außerdem der Docker-Socket (`docker run --network host` oder `docker pull` gingen sonst über den Daemon des Hosts ins Netz) und der SSH-Agent. `docker` gibt es in der Sandbox deshalb nicht, ebenso wenig Tailscale; `devdock --offline-sandbox tailscale …` bricht ab, und ein Tailscale-Marker des Workspaces gilt dort nicht. Wayland und GPU bleiben, GUI-Tests mit Playwright gehen also auch offline. Was ein Tool erst herunterladen muss (Playwright-Browser, `pnpm install` ohne Cache-Treffer), holt man vorher im normalen Container; über die geteilten Volumes und den Workspace steht es danach auch der Sandbox bereit. Claude Code und andere Agenten erreichen ihre API nicht und sind in der Sandbox nutzlos.

Die Sandbox schottet das Netz ab, nicht das Dateisystem. Was in ihr läuft, kann im Workspace und in den Volumes schreiben, die der normale Container mit Netz benutzt, auch Scripts in `.devdock/bashrc.d/` und `~/.local/bin`. Secrets aus `.env` und die Logins im Home-Volume sind darin lesbar, verlassen den Container aber nicht.

OpenKnowledge startet in der Sandbox nicht automatisch, und `ok activate` verweigert dort den Dienst. Die Sandbox teilt die Registry mit dem normalen Container, sieht aber dessen Ports nicht. Sie hielte das Lock eines dort laufenden Servers deshalb für verwaist und startete einen zweiten auf denselben Dateien.

## Umgebungsvariablen

`cp .env.example .env` und ausfüllen. Alles aus `.env` landet als Umgebungsvariable im Container, in dessen Config und damit auch in `docker inspect`. Tokens und API-Keys gehören deshalb in den [Secret-Store](#secrets). `.env`, `secrets/` und `.devdock/` sind gitignored.

Eine Zeile nur mit dem Namen, ohne `=`, reicht die gleichnamige Variable aus der Shell durch, in der `./devdock` läuft; ist sie dort nicht gesetzt, fehlt sie im Container. Der Wert steht dann nicht in `.env`, wohl aber in der Container-Config. Gelesen wird er beim Anlegen des Containers, ein neuer Wert kommt erst nach `./devdock down` an.

Zwei Variablen auf dem Host verlegen die lokale Config aus dem Repo heraus:

- `DEVDOCK_CONFIG` ist das Verzeichnis für `.env` und das generierte `.devdock/host.gitconfig`. Ist sie gesetzt, liest devdock nichts davon mehr aus dem Repo, auch nicht als Rückfall. Das Verzeichnis muss existieren.
- `DEVDOCK_ENV` zeigt auf die Datei mit den Variablen für den Container und ersetzt damit `$DEVDOCK_CONFIG/.env` bzw. `./.env`. Die Datei muss existieren.

```bash
export DEVDOCK_CONFIG=~/.config/devdock
DEVDOCK_ENV=~/secrets/work.env devdock -w ~/work/project
```

Relative Pfade gelten ab dem aktuellen Verzeichnis.

`./devdock` reicht die gewählte `.env` außerdem als `--env-file` an Compose weiter. Ihre Variablen stehen damit auch beim Build bereit, was `DEVDOCK_NEOVIM_CONFIG` braucht. Gibt es die Datei nicht, liest Compose gar keine, auch nicht die `.env` im Repo.

### Secrets

Tokens und API-Keys liegen einzeln unter `secrets/` neben der `.env` (also im Repo oder in `DEVDOCK_CONFIG`), nicht im Klartext in `.env`:

```bash
./devdock secret set GH_TOKEN                  # fragt ohne Echo nach dem Wert
pass show openrouter | ./devdock secret set OPENROUTER_API_KEY   # oder erste Zeile von stdin
./devdock secret set --copy-from-env GH_TOKEN  # oder der jetzige Wert der gleichnamigen Variable der Shell
./devdock secret set --from-env OPENAI_API_KEY # nur ein Verweis: Wert bei jedem Aufruf aus der Shell
./devdock secret set --ssh-key ~/.ssh/id_work # SSH-Key des Hosts, siehe unten
./devdock secret list                          # Namen und Backend, nie Werte
./devdock secret import                        # bekannte Secrets aus .env übernehmen
./devdock secret rm OPENAI_API_KEY
```

Das Backend wählt `./devdock` beim Speichern, die Endung der Datei merkt es sich:

| Backend | Datei | Wann |
| --- | --- | --- |
| `systemd-creds` | `NAME.cred` | Linux mit `systemd-creds` (systemd 256+ für `--user`, etwa Fedora 41+, CachyOS). Verschlüsselt mit dem Host-Key in `/var/lib/systemd/credential.secret` und, falls vorhanden, dem TPM2; an User und Maschine gebunden. |
| `keychain` | `NAME.keychain` (leer) | macOS. Der Wert liegt im Schlüsselbund, Dienst `devdock-NAME`. |
| `file` | `NAME.secret` | Rückfall ohne beides, Klartext mit `0600`. `./devdock` sagt beim Speichern dazu, dass er unverschlüsselt ist. |
| `env` | `NAME.env` (leer) | Nur mit `secret set --from-env`. Kein Wert, sondern ein Verweis: `./devdock` nimmt bei jedem Aufruf die gleichnamige Variable der Host-Shell. Anders als ein Name ohne `=` in `.env` landet sie so nicht in der Container-Config. |

`DEVDOCK_SECRET_BACKEND` erzwingt eines davon. Scheitert `systemd-creds`, etwa weil `systemd-creds.socket` fehlt, bricht `secret set` ab, statt still auf Klartext auszuweichen.

Ein gespeichertes Secret geht wie der Key des [LLM-Proxys](#llm-proxy) nur an die Shell, die tmux-Session oder das Kommando, das `./devdock` gerade öffnet (`compose exec -e NAME`). In der Container-Config, in `docker inspect` und in Prozessen wie `ok-autostart`, die der Entrypoint startet, taucht es nicht auf. Was nicht gespeichert ist oder leer, setzt `./devdock` gar nicht. Steht dieselbe Variable in der Shell des Hosts, gewinnt die. Ausnahmen: `TS_AUTHKEY` geht per Interpolation an den Tailscale-Sidecar (eine Angabe in `.env` oder der Host-Shell geht vor), `LLM_PROXY_KEY` nur bei installiertem `llm-proxy`. Die Offline-Sandbox bekommt keines.

Ein neuer Wert erreicht eine laufende tmux-Session nicht, die hat ihre Umgebung vom ersten Aufruf; dafür `./devdock down` und neu starten. Bekannte Secrets (`GH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `OPENROUTER_API_KEY`, `GREENPT_API_KEY`, `INFOMANIAK_API_KEY`, `LLM_PROXY_KEY`, `TS_AUTHKEY`), die noch mit Wert in `.env` stehen, nennt `./devdock` beim Start und in `secret list`. Dort funktionieren sie weiter, nur eben im Klartext. `./devdock secret import` übernimmt sie und lässt in `.env` an ihrer Stelle einen Kommentar. Speichern lässt sich aber jeder Name.

`secret set --ssh-key PATH` merkt sich einen SSH-Key des Hosts: In `secrets/NAME.sshkey` steht nur sein Pfad, der Key selbst wird nicht kopiert, und NAME ist sein Dateiname, bei einem Symlink der des Links (`secret rm id_work`). Bei jedem `shell`, `tmux`, `exec` und `up` lädt `./devdock` ihn in den SSH-Agent, falls er dort fehlt (`down`, `logs` und Co. fragen nie nach einer Passphrase); die Passphrase fragt `ssh-add` im Terminal des Hosts, danach bleibt er bis zum Ende der Sitzung des Agents geladen. Ohne Terminal (`./devdock exec` aus einem Script) fragt niemand; ein Key mit Passphrase bleibt dann ungeladen, und `./devdock` sagt, warum. In den Container gelangt er nur als Teil des Agents, nie als Variable.

Einen Agent muss niemand von Hand starten. Antwortet unter `SSH_AUTH_SOCK` keiner (Variable fehlt, oder sie stammt aus einer alten Sitzung), startet `./devdock` unter Linux einen eigenen unter `$XDG_RUNTIME_DIR/devdock/ssh-agent.sock` und nimmt ihn beim nächsten Aufruf wieder, solange er läuft. Keys in diesem Agent verfallen nach 12 Stunden, damit sie nach einem Logout nicht bis zum Neustart in einem verwaisten Prozess liegen; der nächste Aufruf lädt sie neu. Auf dem Mac gibt es immer den Agent von launchd. Ein Container hängt am Socket, den er beim Start bekommen hat: Wird der Agent danach neu gestartet, erreicht ihn der Container erst nach `./devdock down`.

#### Im Container verdeckt

Weder `.env` noch `secrets/` werden in den Container eingebunden. Liegen sie aber im Workspace, etwa beim Arbeiten am devdock-Repo selbst (`cd ~/code/devdock && ./devdock`), mit `-w` auf ein Verzeichnis darüber oder mit `DEVDOCK_CONFIG` bzw. `DEVDOCK_ENV` im Workspace, sähe der Container sie über dessen Bind-Mount. `./devdock` erzeugt dann das Overlay `.devdock/<projekt>.mask.yml`: eine leere, read-only Datei (`.devdock/empty`) über der `.env` und ein leeres, read-only `tmpfs` über `secrets/`. Beim Start sagt es, was verdeckt ist. `secrets/` legt es dafür vorab mit `0700` an, sonst erzeugte Docker den Mountpoint als root. Eine `.env`, die erst bei laufendem Container entsteht, ist bis zum nächsten `./devdock down` sichtbar.

#### Was der Store schützt und was nicht

Der Store hält Secrets aus `.env`, aus der Container-Config (`docker inspect`), aus Backups und kopierten Home-Verzeichnissen und aus einem versehentlichen `git add` heraus. Die Maske verhindert, dass `cat`, `grep` oder ein neugieriger Agent im Container sie im Workspace finden.

Eine Sicherheitsgrenze gegen Code im Container ist er nicht. Die Secrets stehen in der Umgebung jeder Shell, die `./devdock` öffnet, und damit jedes Prozesses darin. Vor allem hängt ohne Offline-Sandbox der Docker-Socket des Hosts im Container, und wer ihn hat, hat effektiv root auf dem Host: `docker run -v /:/host …` umgeht jede Maske, liest die `.env` und kann über den Host sogar `systemd-creds` entschlüsseln lassen. Auf dem Host gilt dasselbe für jeden Prozess des eigenen Users. Fremden Code ohne Netz und ohne Secrets führt nur die [Offline-Sandbox](#offline-sandbox) aus.

### Neovim-Config

```bash
# .env
DEVDOCK_NEOVIM_CONFIG=https://github.com/you/nvim-config
```

`DEVDOCK_NEOVIM_CONFIG` ist das Git-Repo, das der Build nach `~/.config/nvim` klont, bevor er Plugins und Mason-Tools installiert. Ohne die Variable (oder leer) ist es [nvim-config-next](https://github.com/spearwolf/nvim-config-next). Geklont wird beim Build ohne SSH-Agent und ohne Token; das Repo muss also per HTTPS öffentlich erreichbar sein. Gesetzt in der Shell des Hosts, gewinnt die Variable gegenüber `.env`.

Wirksam wird ein neuer Wert mit `./devdock build`; Docker baut dabei erst ab dem Neovim-Layer neu. Im Home-Volume ändert das allein nichts, denn `devdock-entrypoint` kopiert nur, was dort ganz fehlt (siehe [Home-Volume](#home-volume)). Zum Wechseln im Container `rm -rf ~/.config/nvim ~/.local/share/nvim ~/.local/state/nvim`, dann `./devdock down` und `./devdock`. Weil alle Workspaces das Volume teilen, gilt die neue Config danach überall.

### LLM-Proxy

Ist auf dem Host `llm-proxy` installiert, kümmert sich `./devdock` beim Betreten des Containers (`./devdock`, `shell`, `exec`) darum: Läuft der Proxy nicht (`llm-proxy status`), startet es ihn mit `llm-proxy start`. Den Key nimmt es aus `LLM_PROXY_KEY` in der Shell des Hosts, sonst aus dem [Secret-Store](#secrets) (`./devdock secret set LLM_PROXY_KEY`), sonst auf dem Mac aus dem alten Schlüsselbund-Eintrag (`security find-generic-password -s llm-proxy-key`). Er geht nur an die Shell, die tmux-Session oder das Kommando, das `./devdock` gerade öffnet; opencode liest ihn als `{env:LLM_PROXY_KEY}`. In `.env`, der Compose-Config und der Kommandozeile von `docker compose` taucht er nicht auf, `up` und Prozesse aus einem früheren Aufruf bekommen ihn nicht. Ohne `llm-proxy` auf dem Host ändert sich nichts, ebenso in der Offline-Sandbox, die den Proxy nicht erreicht. Fehlt nur der Key, startet der Container mit einem Hinweis ohne ihn.

Erreichbar ist der Proxy im Container wie jeder Dienst des Hosts: im Host-Netz unter `localhost`, in einem Tailscale-Workspace unter `host.docker.internal`.

## Hinweise

- Beim ersten `git clone git@github.com:…` fragt ssh einmal nach dem Host-Key. Die Bestätigung landet in `~/.ssh/known_hosts` im Home-Volume und gilt danach in jedem Container und Workspace. Ohne SSH-Agent geht Git über HTTPS und den gh-Credential-Helper (`git clone https://github.com/…`).
- `config/mise.toml` steht auf `latest`. `./devdock build` holt nur dann neue Versionen, wenn der Layer neu gebaut wird. `./devdock build --upgrade` erzwingt das ab dem mise-Layer; apt-Pakete und Basis-Setup bleiben im Cache. Danach baut Docker allerdings auch die späteren Layer neu (Playwright-Deps, Neovim-Plugins). `--no-cache` baut alles neu.
- `./devdock --help` und diese README beschreiben dieselben Kommandos, Optionen und Variablen. `tests/help.sh` prüft das gegen den Code (ohne Docker); wer ein Kommando ergänzt, trägt es in beiden nach.
- Aus dem devdock-Repo ist im Container nichts eingebunden. Was er aus `config/` braucht, kopiert der Build ins Image; Änderungen daran wirken also erst nach `./devdock build`.
- `w` wechselt in den Workspace, `w src/lib` in ein Verzeichnis darin. Der Prompt zeigt den Workspace-Pfad als dessen Namen (`devdock/bin` statt `/home/…/devdock/bin`). Dafür steht in `directory.substitutions` der Starship-Config `'$DEVDOCK_WORKSPACE' = '$DEVDOCK_NAME'`. Starship selbst kennt keine Variablen; die Shell setzt beide in eine Kopie unter `$XDG_RUNTIME_DIR` ein und erneuert sie, sobald `~/.config/starship.toml` sich ändert.
