# Sidelong

An open source macOS menu-bar + window app (SwiftUI, SwiftPM, macOS 14+, no Dock icon) that collects
workspace tools as **modules**. It's made for one screen only: the Corsair XENEON EDGE, standing in portrait.

This repository is public. Never commit personal data: names, home folders, IP addresses, device serials, keys, project
names or real screenshots. A user's own desk goes in `~/.config/sidelong/`, never in code (docs/shared-monitor.md), and
README screenshots come from made-up data (scripts/screenshots).

## Build & run

- `./build.sh`: release build, then wraps it into `build/Sidelong.app` and signs it (see below).
- `./build.sh --install`: also replaces `~/Applications/Sidelong.app` and launches it.
- `scripts/check.sh`: every check a pull request must pass (tests, build, companion scripts). Run it on a Mac on the
  latest commit, with the target branch merged in, before merging: there is no CI build on GitHub.
- `swift build` alone only checks that it compiles; the app needs the bundle (Info.plist, LSUIElement).
- Signed ad-hoc by default. Set `SIGN_IDENTITY` in `build.local.env` (not in git) to a certificate of your own, so
  Input Monitoring survives rebuilds.

## Releases

Every new version follows docs/releasing.md: bump `VERSION`, add its section to `CHANGELOG.md`, merge, then push the
tag `vX.Y.Z`. `.github/workflows/release.yml` builds and publishes it. Never upload a build by hand.

## Layout

```
Sources/Sidelong/
  App/       shell: @main app, dashboard window, menu bar, ModuleRegistry + ModuleCatalog
  Core/      MonitorModule protocol, shared helpers (Fmt, AgentText), the look (Theme, Components) — no module-specific
             code
    Agents/         this account's AI coding sessions, shared by the modules through one AgentStore (made in
                    ModuleCatalog). One AgentSessionSource per tool in Sources/; ClaudeCodeSource reads
                    ~/.claude/sessions/<pid>.json, the transcript's tail and the session's child shell commands
  Modules/   one folder per module; modules never import each other's types
    Displays/       brightness and contrast of the screens, plus (only with a ~/.config/sidelong/displays.json, read by
                    DisplaysSetup.swift) switching a monitor shared with a PC (DDC via m1ddc). The monitor follows the
                    keyboards and a Logitech mouse follows the monitor (HID++ CHANGE_HOST); which OS the PC runs is
                    told by ping TTL. Links: sidelong://<module id>/<path> (App/URLRouter.swift)
    Runtimes/       which agents work where: one row per user account per machine, with its live sessions: this
                    account's from AgentStore, the rest read-only through the CLIs inside Multica.app (its server
                    knows every machine's daemon) and Orca.app (this Mac, plus paired servers from
                    `orca environment list`). Names: the runtime's custom name in Multica, else system + user learned
                    from the folders its runs used. A session that Multica or Orca started is merged into their line.
                    Plain terminal sessions of other accounts aren't visible
    ClaudeUsage/    Claude Code subscription usage (local logs + plan limits); projects with a running agent are
                    highlighted
    AnthropicAPI/   Claude API (Console organization) usage and cost via the Usage and Cost Analytics API
companions/  what runs on the PC of a shared monitor: linux/kvm-follow.py (+ install.sh), and one-off switch-to-mac
             scripts for Linux and Windows
examples/    templates for the user's own config files
```

## Adding a module

1. Create `Modules/<Name>/` with a class conforming to `MonitorModule` (`Core/MonitorModule.swift` documents every hook).
   Small modules can be the `ObservableObject` themselves (then `changes` comes for free); bigger ones wrap a store,
   like `ClaudeUsageModule` wraps `UsageStore`.
2. Add an instance to `ModuleCatalog.make()` in `App/ModuleRegistry.swift`. Order there = order on screen.
3. That's it: the shell gives it a collapsible dashboard section, a menu-bar dropdown section, a slot in the
   menu-bar title (`menuBarText`), and an on/off toggle behind the settings button.

A module can return several `sections`. Sections with the same id share one place with a tab for each: that's how
"Usage" holds both the token count and the API cost.

Conventions:
- Settings keys are prefixed with the module id (`"<id>.something"`); app-wide keys use `"app."`.
- Keep `init` cheap. Start timers/watchers in `start()`, tear them down in `stop()`.
- Poll cheaply and back off. The Claude module only re-reads logs while an agent is running, and throttles its
  network call. Run heavy work off the main actor.
- The window is one vertical column. It runs full screen on a portrait XENEON EDGE touchscreen
  (540×1920 pt, often at 130% UI scale), so lay modules out to fit ~380–540 pt wide and keep tap targets reasonable.
- Most urgent first: what needs the user is a card above every section (`makeBanner()`), then agents, limits and usage.
  The display buttons are last, because the bottom of the screen is the easiest to reach.
- Colors, fonts and shared controls come from `Core/Theme.swift` and `Core/Components.swift`; the dashboard is always
  dark. Yellow only means that an agent needs the user, coral only that something is wrong or about to run out, green
  that an agent is running, and blue everything else that's on, selected or measured.
- Little text: one line per item, with icons and colors (`CountBadge`) instead of words that repeat them. No captions,
  explanations or "updated at" lines on screen: details open with a tap (tooltips don't work on the touchscreen),
  rare facts and actions go in the header's `MoreMenu`, app settings behind the top bar's button. Only problems and things that
  need the user get a line of their own. No endless animations (a pulsing symbol redraws the window all the time).
- Window placement and full screen live in `App/MainWindowController.swift`: it opens full screen on the XENEON EDGE
  the first time, then restores the window's frame and macOS (native) full screen at launch. SwiftUI disables native
  full screen for this window by default (the green button then only zooms); `.allowsNativeFullScreen()` on
  DashboardView turns it back on. Keep that.
- Secrets: the Claude module reads Claude Code's OAuth token from Keychain and sends it only to api.anthropic.com.
  Never refresh or log it.
  The Anthropic API module keeps an Admin API key (sk-ant-admin…) the user pastes in, in the login Keychain
  (`AdminKey.swift`), and sends it only to api.anthropic.com. Never log it.
