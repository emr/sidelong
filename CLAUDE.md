# Sidelong

An open source macOS menu-bar + window app (SwiftUI, SwiftPM, macOS 14+, no Dock icon) that collects
workspace tools as **modules**. It's made for the Corsair XENEON EDGE, standing in portrait. Without one, the same
dashboard slides in from the right edge of the screen as a side panel.

This repository is public. Never commit personal data: names, home folders, IP addresses, device serials, keys, project
names or real screenshots. A user's own desk goes in `~/.config/sidelong/`, never in code (docs/shared-monitor.md), and
README screenshots come from made-up data (scripts/screenshots). scripts/mockup puts them on the desk picture. One
exception: scripts/mockup/screen.jpg, a screenshot the owner gave for that picture, with everything personal replaced.
Never commit an unedited one.

## Build & run

- `./build.sh`: release build, then wraps it into `build/Sidelong.app` and signs it (see below).
- `UNIVERSAL=1 ./build.sh`: for Apple silicon and Intel, as releases are. Without it, only for the Mac you build on.
- `./build.sh --install`: also replaces `~/Applications/Sidelong.app` and launches it.
- `scripts/check.sh`: every check a branch must pass (tests, build, companion scripts). It needs a Mac, and there is no CI
  build on GitHub.
- `swift build` alone only checks that it compiles; the app needs the bundle (Info.plist, LSUIElement).
- Signed ad-hoc by default. Set `SIGN_IDENTITY` in `build.local.env` (not in git) to a certificate of your own, so
  Input Monitoring survives rebuilds.

## Getting a change into main

No GitHub pull requests. Each change gets its own branch:

1. Merge `main` into the branch and push it.
2. Someone who didn't write the change reviews it, also for personal data. A fresh agent will do.
3. Fix what the review finds. If `main` has moved, merge it in again. Then run `scripts/check.sh` on a Mac on the branch's
   latest commit.
4. Squash the branch into one commit on `main`, with the repository's owner as its author (`git commit --author`, as in the
   merges already on `main`; their name there is fine, unlike in the code). If `main` moved after the check, go back to
   step 3. Never force-push `main`.

## Releases

Every new version follows docs/releasing.md: bump `VERSION`, add its section to `CHANGELOG.md`, get it into `main`, then
push the tag `vX.Y.Z`. `.github/workflows/release.yml` builds and publishes it. Never upload a build by hand.

## Layout

```
Sources/Sidelong/
  App/       shell: @main app, dashboard window, menu bar, ModuleRegistry + ModuleCatalog. DashboardView has three views, picked
             at the top (`BoardView`): Line (the modules' `sections`), DayView (their `day`) and StackView (their `cards`, and
             behind them what's over, which StackHistory makes from the same `day`s).
             SidePanel shows the same DashboardView at the screen's edge; StatusItem is the menu-bar icon that opens it; AlertCenter shows the
             modules' `alerts` as notifications. Updater installs new releases with Sparkle, only in release builds
             (docs/releasing.md); UpdateFlow is its logic
  Core/      MonitorModule protocol, shared helpers (Fmt, AgentText), the look (Theme, Components, Glass, NowLine) — no
             module-specific code
    Workspace/      the other computers of the desk, shared by the modules through one WorkspaceStore (made in
                    ModuleCatalog): it finds them, pairs with Sidelong's agent on them (AgentConnection, encrypted with
                    NoiseLink) and keeps ~/.config/sidelong/workspace.json. WorkspaceRules decides when the workspace
                    moves and what goes along: one device, monitor or button moves everything. WorkspaceMember is the other
                    side: this Mac in another Mac's workspace, where it does what the agent does elsewhere (joined.json)
    Agents/         this account's AI coding sessions, shared by the modules through one AgentStore (made in
                    ModuleCatalog). AITool lists the tools; one AgentSessionSource per tool in Sources/. ClaudeCodeSource
                    reads ~/.claude/sessions/<pid>.json, the transcript's tail and the session's child shell commands;
                    the others have no such file, so TranscriptSource takes their newest logs while their process runs
  Modules/   one folder per module; modules never import each other's types
    Displays/       brightness and contrast of the screens, plus the workspace: WorkspaceSwitcher feeds the rules with what
                    this Mac (MacInputs, DDC) and the agents see, and does what they say; WorkspaceViews has the setup, with
                    a picture of the desk (DeskMap draws a Desk). MemberDevices does this Mac's part in another Mac's
                    workspace. The older way, until a computer is added (only with a
                    ~/.config/sidelong/displays.json, read by DisplaysSetup.swift): switching a monitor shared with a PC
                    (DDC via m1ddc or BetterDisplay, on an Intel Mac via IntelDDC). The monitor follows the keyboards and a
                    Logitech mouse follows the monitor (HID++ CHANGE_HOST); which OS the PC runs is told by ping TTL.
                    Links: sidelong://<module id>/<path> (App/URLRouter.swift)
    Runtimes/       which agents work where: one row per user account per machine, with its live sessions: this
                    account's from AgentStore, the rest read-only through the CLIs inside Multica.app (its server
                    knows every machine's daemon) and Orca.app (this Mac, plus paired servers from
                    `orca environment list`). Names: the runtime's custom name in Multica, else system + user learned
                    from the folders its runs used. A session that Multica or Orca started is merged into their line.
                    Plain terminal sessions of other accounts aren't visible. ClaudeProjectsClient adds the threads of
                    the user's Claude Projects (cloud) from an undocumented service; off until the user turns it on.
                    SessionWindow opens the window a session runs in: a tap on a card that needs you, which
                    then moves to the list (SeenSessions). AgentHistory remembers when each agent worked in the last
                    week, on what, what it said at the end and when it waited for the user, because no tool tells: it only
                    knows what happened while Sidelong ran.
                    UsageStore.worked fills in the rest for this Mac, from the logs
    AIUsage/        tokens and plan limits of the AI coding tools. Logs/: one UsageLog per tool, reading its own files;
                    Limits/: one LimitsClient per tool with a plan. Projects with a running agent are highlighted
    APICost/        usage and cost of API accounts: one CostService per provider (Anthropic, OpenAI, OpenRouter)
agent/       what runs on the other computers of a workspace: one Go program for Linux and Windows (README.md there has the
             protocol, which Core/Workspace speaks too), and its installers
companions/  the older setup: what runs on the PC of a shared monitor: linux/kvm-follow.py (+ install.sh), and one-off switch-to-mac
             scripts for Linux and Windows
examples/    templates for the user's own config files
```

## Adding a module

1. Create `Modules/<Name>/` with a class conforming to `MonitorModule` (`Core/MonitorModule.swift` documents every hook).
   Small modules can be the `ObservableObject` themselves (then `changes` comes for free); bigger ones wrap a store,
   like `AIUsageModule` wraps `UsageStore`.
2. Add an instance to `ModuleCatalog.make()` in `App/ModuleRegistry.swift`. Order there = order on screen.
3. That's it: the shell gives it a dashboard section with a "…" menu that collapses it, a menu-bar dropdown section, a slot in the
   menu-bar title (`menuBarText`), and an on/off toggle behind the settings button.

For the other two views, return `cards` (`Core/BoardCard.swift`: what's in front is decided by a card's rank) and `day`
(`Core/DayPlan.swift`: columns with blocks of work, and events to come). Both are optional, and the views know nothing of
the modules behind them. A card with the `lane` of such a column shows its earlier work when it's opened
(`Core/WorkHistory.swift`).

A section whose data takes a moment sets `isLoading` until its first reading is in (or has failed): the shell then shows its
`skeleton`, and at launch the sections below wait with it, so nothing on screen moves.

A module can return several `sections`. Sections with the same id share one place, and its "…" menu picks one: that's how
"Usage" holds both the token count and the API cost. A section with `isDocked` stays at the bottom of the screen.

## Adding an AI tool or an API provider

Add the tool to `AITool`, then whichever of these it has: a `UsageLog` (`UsageLogs.all`), a `LimitsClient`
(`LimitsClients.all`), a session source (`AgentSources.all()`). An API provider is a `CostService` (`CostServices.all`).
Views and stores need no change. A tool that isn't installed must cost nothing and show nothing. Test each reader with a
made-up file in `Tests/`: `swift test`.

## Conventions

- Settings keys are prefixed with the module id (`"<id>.something"`); app-wide keys use `"app."`.
- Keep `init` cheap. Start timers/watchers in `start()`, tear them down in `stop()`.
- Poll cheaply and back off. AI Usage only re-reads logs while an agent is running, and throttles its
  network calls. Run heavy work off the main actor.
- The window is one vertical column. It runs full screen on a portrait XENEON EDGE touchscreen
  (540×1920 pt, often at 130% UI scale), so lay modules out to fit ~380–540 pt wide and keep tap targets reasonable.
- In the Line view, the line down the middle is now (`Core/NowLine.swift`): left of it is what has been, right of it what is and what's
  left. Rows are `NowRow`s, bars end at the line, and a limit's bar slides under it as time passes. So nothing needs a
  legend. Whatever lies across the line covers it (`openedCard()`, `hidesNowLine()`).
- Most urgent first: agents that need the user (a section's `urgent`, which also shows while it's collapsed), then the other
  agents, limits and usage. Setups go above them all (`makeBanner()`). The display buttons are docked at the bottom, which is
  the easiest to reach, and don't scroll away.
- Colors, fonts and shared controls come from `Core/Theme.swift` and `Core/Components.swift`. The dashboard is light or dark
  as macOS says, so every color has both: never write a plain `Color` in a view, and look at a change in both. Yellow only
  means that an agent needs the user, coral only that something is wrong or about to run out, green that an agent is running,
  and blue everything else that's on, selected or measured.
- No clock and no date on the dashboard: the Mac has them. Times are how long something took or takes ("2h 11m"). Only a
  scale (the hours of the Day view) and an opened limit's details have times of day.
- Liquid Glass (`Core/Glass.swift`) is only for what floats over the dashboard and is pressed: the dock, and the switch and
  round buttons at the top. Content stays solid, and nothing on glass is glass itself (`dockKey`, `Theme.control`). Before macOS
  26 the same shapes are solid, so a change needs a look there too. Corners in corners run parallel (`Theme.Radius`).
- Little text: one line per item, with icons and colors (`CountBadge`) instead of words that repeat them. No captions,
  explanations, section titles or "updated at" lines on screen: details open with a tap (tooltips don't work on the
  touchscreen), rare facts and actions go in the section's `menu`, app settings behind the top bar's button. Only problems and things that
  need the user get a line of their own. No endless animations (a pulsing symbol redraws the window all the time).
- Window placement and full screen live in `App/MainWindowController.swift`: it opens full screen on the XENEON EDGE
  the first time (or, without one, the side panel is on and the window stays closed), then restores the window's frame
  and macOS (native) full screen at launch. SwiftUI disables native full screen for this window by default (the green
  button then only zooms); `.allowsNativeFullScreen()` on DashboardWindow turns it back on. Keep that.
- Updates: the private key that signs them is only in the secret `SPARKLE_PRIVATE_KEY` of the GitHub environment `release`
  and in its owner's Keychain. Never print it. Changing `Resources/update-key.txt` cuts every installed copy off from updates.
- Secrets: `Limits/` and `ClaudeProjectsClient` read the logins the AI tools keep (Keychain or their own files), and
  send each one only to that tool's own service, through `PrivateRequest` (no redirects, no cookies). Never refresh,
  write or log them.
  API Cost keeps the keys the user pastes in in the login Keychain (`Core/Keychain.swift`), and sends each only to its
  provider. Never log them.
