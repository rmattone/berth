# DevPorts

A macOS menu bar app that shows the dev servers listening on your machine (Vite, Laravel, Django, Next, Docker containers...) and lets you stop them with one click.

The icon shows how many dev servers are running. Click it to see each one with its port, process and project folder.

## Install

Requires macOS 14 or later and Xcode (or the Command Line Tools).

```sh
make install
```

This builds the app, copies it to `~/Applications/DevPorts.app` and starts it. Turn on "Launch at login" in its menu to keep it around.

## Make targets

| Target | What it does |
| --- | --- |
| `make install` | Build, install to `~/Applications` and launch |
| `make uninstall` | Quit and remove the installed app |
| `make run` | Build and launch from the project folder, without installing |
| `make list` | Print what the app sees, in the terminal |
| `make test` | Run the unit tests |
| `make clean` | Remove build output |

## What each row shows

* A tile and badge for the detected framework (Vite, Next.js, Laravel, Django, Rails, Postgres, Redis and more), guessed from the command line or the Docker image.
* The project name: the nearest folder with a project marker (`package.json`, `composer.json`, `.git`...), not the raw working directory.
* Git branch, uptime, memory, and CPU when it is above 1%.
* A LAN badge when the server is reachable from your network (bound to `*` or `0.0.0.0`). Click it for a QR code to open the server on your phone.
* For containers: the image and the internal port (`→ 5432`).

## Projects

Related servers and containers are grouped into one card, with a "Stop project" button. A row joins a project when:

* it lives in the same git repository. Worktrees count as their main repository, and when the main checkout and its worktrees sit side by side in one folder, that folder is the project (`acme/code` and `acme/feature` become `acme`).
* its command line names another server's port. It is shown as a proxy (`Proxy → :8021`).
* it holds a connection to another server's port. Connections come and go, so a link stays once it has been seen, for as long as both servers run.

A container joins at most one project, so a database shared by two apps never merges them. It uses its compose folder, then its name (`acme-demo-db` joins `acme`), then the apps connected to it if they all belong to the same project. Otherwise it stays under Containers.

## Using it

* Click the stop button on a row to stop that server. It gets SIGTERM (like Ctrl+C) and, if it is still alive after 2 seconds, SIGKILL.
* Docker containers are stopped with `docker stop`, so Docker itself keeps running.
* Click a row to open `http://localhost:<port>` (not for databases).
* Hover a row for buttons that open the project in your editor (Cursor, VS Code, Zed, JetBrains...) and terminal (Ghostty, iTerm, Warp, Terminal), and a tooltip with the full command.
* Right click a row for more: copy URL, copy network URL, reveal in Finder, copy PID, force kill.
* "Stop all" stops every dev server and container in the list. It never touches system processes.
* "Show system ports" (gear menu) also lists system listeners (AirPlay, Spotify, IDE helpers). Killing one of those asks for confirmation.

The binary also works from the terminal:

```sh
.build/release/DevPorts --list          # dev servers only
.build/release/DevPorts --list --all    # everything
.build/release/DevPorts --kill 5173     # refuses system processes
```

## Agent sessions (Claude Code, Codex)

DevPorts can show your coding agent sessions above the servers, with their state:

* **Working**: running a turn.
* **Needs you**: waiting on a permission prompt, a question or a plan to approve. The menu bar icon shows a raised hand.
* **Ready**: finished and waiting for your next prompt, with the first line of its last answer.
* **Idle**: started, nothing asked yet.

Each row shows the servers of the same project, so you can see which agent owns which ports. Click a row to bring its terminal forward. You get a notification when a session needs you and when it finishes a turn (not when you cancel one). Turn them off in the gear menu. Rows and notifications use the Claude and Codex app icons when those apps are installed.

The states come from the agents' hooks. To connect them, choose "Set Up Agent Hooks" in the gear menu (or run `DevPorts --install-hooks`). It adds DevPorts hooks to `~/.claude/settings.json` and `~/.codex/hooks.json`, for whichever of the two is installed. Your other hooks and settings stay as they are, and each file is backed up as `<file>.bak-devports` before the first change. "Remove Agent Hooks" (or `DevPorts --uninstall-hooks`) takes them out again. To review the hooks before adding them, run `DevPorts --print-hooks claude` or `DevPorts --print-hooks codex`.

Codex asks you to trust new hooks the next time it starts. Choose "Trust all and continue", otherwise its sessions won't show up. Sessions that were already running pick up the hooks only after a restart.

Some moments fire no hook: rejecting a permission prompt, pressing Esc, or an approved command that runs for a while. So every 5 seconds DevPorts checks what the agent is really doing and corrects a stale state. For Claude Code it reads the status Claude keeps in `~/.claude/sessions/<pid>.json` (busy, waiting or idle). For Codex, a new process in the session's folder after an approval prompt means the prompt was approved. These corrections never send a notification, except when they find a session waiting for you that the hooks missed.

Codex runs its hooks from a shared background service that outlives your tabs, so DevPorts matches each Codex session to the tab that shows it, using Codex's own log (`~/.codex/logs_2.sqlite`). When that tab closes, the session goes away. This also lets a click bring the right terminal forward.

Each hook runs `DevPorts --agent-event <agent>`, which writes one small JSON file per session to `~/Library/Application Support/DevPorts/agents/` and exits. Nothing leaves your machine. Sessions disappear when the agent process exits.

## How dev servers are detected

A listening TCP port counts as a dev server when:

1. its port is below 49152 (higher ports are random ones used by apps and IDE helpers), and
2. the process is a known dev runtime (node, bun, deno, python, php, ruby, java, go, dotnet, postgres, redis and others), or it was started from a folder inside your home directory (but not `~/Library`).

Ports held by Docker, OrbStack or vpnkit are matched to the container that publishes them, whatever the port number.

To change the rules, edit `Sources/DevPorts/PortFilter.swift` and run `make install` again.

## Limitations

* Processes running as root (for example started with `sudo`) cannot be stopped. The row shows "Permission denied".
* Tools that restart their child processes (nodemon, `brew services`, Docker restart policies) may bring a server back after you stop it.
