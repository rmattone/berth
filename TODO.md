# TODO

## Before publishing on GitHub

### Must do

* [x] Remove client names from examples. `Sources/DevPorts/Grouping.swift` (header comment), `Sources/DevPorts/ProjectInfo.swift` (`gitGroup` doc comment) and the README "Projects" section use real project names. Replace them with neutral ones like `acme/code` and `acme-db`.
* [ ] Screenshots for the README. Generate them with `.build/release/DevPorts --snapshot out.png [--dark] [--hover]` from a fixture with fake project names, so no real projects, branches or LAN IP show up.
* [ ] Add a LICENSE (MIT is the usual choice).
* [ ] Pick the final name (check "DevPorts" is not taken on GitHub or the App Store) and change the bundle ID in `Resources/Info.plist` from `local.devports.DevPorts` to something like `io.github.<user>.devports`.
* [ ] `git init`, first commit, create the GitHub repository.

### Should do

* [ ] Tests for the pure parsing logic: lsof `-F` output, ps `etime`, Docker port ranges (`0.0.0.0:8000-8001->8000-8001/tcp`), `Format.dockerUptime`, `Grouping.mentions`, framework detection, and the grouping rules (worktree siblings, proxy, shared database container).
* [ ] GitHub Actions workflow on a macOS runner: `swift build` and `swift test`.
* [ ] App icon (Finder and System Settings > Login Items show the generic one).
* [ ] README additions:
  * Privacy note: the app only runs `lsof`, `ps` and `docker` locally and makes no network calls.
  * Requirements: macOS 14 or later, Xcode or the Command Line Tools.
  * Development section: `--list`, `--list --all`, `--kill <port>`, `--snapshot`.
  * Install is build from source (`make install`) for now.

### Distribution (decide later)

* [ ] Downloadable `.app` in GitHub Releases. Needs an Apple Developer ID ($99/year) plus notarization, otherwise Gatekeeper blocks it for anyone who downloads it.
* [ ] Homebrew cask, which also expects a signed and notarized app.

## Not tested yet

These paths compile but have never been run end to end:

* [ ] "Stop project" on a real project card.
* [ ] Stopping a Docker container from the app (`docker stop`).
* [ ] "Launch at login" (toggle, log out, log back in).
* [ ] Remembered connection links inside the running app (a link seen once should keep two servers grouped across scans).
* [ ] QR code popover for LAN servers, opened from a phone.

## Agent sessions (branch `feature/agent-status`)

### Setup checklist (what must be in place for agents to show up)

1. **App installed at `~/Applications/DevPorts.app`** (`make install`). The hooks call the binary at that path. If the app moves, choose "Update Agent Hooks" in the gear menu.
2. **Hooks installed.** Gear menu, "Set Up Agent Hooks" (or `DevPorts --install-hooks`). This writes `~/.claude/settings.json` and `~/.codex/hooks.json` and backs each one up as `<file>.bak-devports`. The gear menu shows each agent as "connected" or "not connected".
3. **Claude Code**: nothing else to do. Sessions pick up the hooks right away.
4. **Codex**: on its next start Codex says the hooks are new. Choose "Trust all and continue", otherwise they never run. Sessions that were already open need a restart. Tested with codex-cli 0.172.0.
5. **Notifications**: allow DevPorts when macOS asks. System Settings > Notifications > DevPorts should be set to Banners (or Alerts).
6. **Focus modes block the banners.** Add DevPorts to the allowed apps of every Focus you use, otherwise notifications only land silently in Notification Center. Screen sharing or mirroring hides them too, unless "Allow notifications when mirroring or sharing the display" is on.
7. **Logos**: the rows and notifications use the icons of the Claude desktop app and the Codex app (`ChatGPT.app`, bundle `com.openai.codex`). Without them, the tiles fall back to letters.

### Troubleshooting

* Session missing from the panel: check that the gear menu says "connected", then look in `~/Library/Application Support/DevPorts/agents/` for a `<agent>-<session>.json` file. No file means the hook did not run (Codex not trusted, or the app path changed).
* No banner: run "Send Test Notification in 5s" from the gear menu and switch apps. Then check Focus. `~/Applications/DevPorts.app/Contents/MacOS/DevPorts --notification-settings` prints what macOS allows and what is in Notification Center.

### Verified

* [x] Claude Code hooks in a real session: working, ready, last answer shown, process and Ghostty detected.
* [x] Codex hooks in a real session: approval prompt shown as "Needs you, Wants to run: ...".
* [x] Banners for "done" outside Focus, with the agent icon attached.
* [x] Stale states corrected with real processes: Claude "Needs you" to "Working" from its status file, Codex "Needs you" to "Working" when the approved command starts.
* [x] Closing a Codex tab removes its session (matched through Codex's logs), and a tab that moved on with /new keeps only its latest session.
* [x] Hook installer on copies of the real files: keeps foreign hooks, no duplicates on a second run, uninstall restores the files, leaves an unreadable file untouched.

### Still to do

* [ ] Clicking a row or a notification brings the terminal forward: confirm it in daily use.
* [ ] Focus the exact tab or pane, not only the app: iTerm via `ITERM_SESSION_ID`, tmux via `TMUX_PANE`, Ghostty and Terminal.app to investigate. The hook already records these.
* [ ] Codex: check `Interrupt` (Esc) and `SessionEnd` in a real session.
* [ ] Codex: a rejected approval that does not abort the turn, and parallel tool calls, are not corrected (only approvals are, via child processes). Claude covers both through its status file.
* [ ] Codex tab matching reads `~/.codex/logs_2.sqlite` (undocumented). If Codex changes its log format, sessions stay until a tab in the same folder closes. `DevPorts --agents-debug` shows the tabs and matches.
* [ ] Claude's `~/.claude/sessions/<pid>.json` is undocumented. If Claude Code changes it, corrections stop silently (the hooks keep working). Worth a warning in the gear menu when no status file is found for a live Claude session.
* [ ] `make uninstall` should run `--uninstall-hooks` first, otherwise the hooks keep pointing at a missing binary (harmless, but noisy).
* [ ] The installer rewrites `settings.json` with sorted keys (JSONSerialization does not keep key order). Valid, but noisy if you keep that file in git.
* [ ] Tests for the `AgentHooks` merge (the event mapping and the stale state corrections are covered in `Tests/DevPortsTests`).
* [ ] "Needs you" as a time sensitive notification, so it can break through Focus. Needs the time sensitive entitlement, which needs a Developer ID signature (see Distribution).
* [ ] README screenshot with the Agents section (fake project names).

## Feature ideas

* [ ] Notification when a new dev port opens, or when a server disappears without being stopped from the app (crash).
* [ ] Health check: a quick HTTP request per server, showing the status code or "not responding".
* [ ] Favorites: a saved start command per project, to restart stopped servers from the menu.
* [ ] Global keyboard shortcut to open the panel.
