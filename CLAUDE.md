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
- `./build.sh --install`: also replaces `~/Applications/Sidelong.app` and launches it, or the one in `/Applications` if it's there.
- `scripts/check.sh`: every check a branch must pass (tests, also with optimization, the app, the agent, scripts, personal data).
  It needs a Mac, and there is no CI build on GitHub. `--quick` is for unfinished work.
- `swift build` alone only checks that it compiles; the app needs the bundle (Info.plist, LSUIElement).
- Signed ad-hoc by default. Set `SIGN_IDENTITY` in `build.local.env` (not in git) to a certificate of your own, so
  Input Monitoring survives rebuilds. Releases are signed with the owner's Developer ID and notarized by Apple.

## Getting a change into main

No GitHub pull requests. Each change gets its own branch:

1. Push it. Merge `main` in only if they conflict: the check does that by itself. What users will notice gets a file of its own in
   `changes/`, such as `changes/swipes.md`, written like the entries of `CHANGELOG.md`, which only a new version changes.
2. Someone who didn't write the change reviews it, also for personal data. A fresh agent will do. Fix what the review finds.
3. Check it on a Mac, as it would be in `main`. This needs no other copy of the repository and leaves nothing to clean up:

   ```sh
   cd ~/Library/Caches/sidelong-check/repo && git fetch -q origin main &&
     s=$(git show FETCH_HEAD:scripts/check-branch.sh) && bash -c "$s" check-branch <branch>
   ```

   On a new Mac, first `git clone https://github.com/emr/sidelong.git ~/Library/Caches/sidelong-check/repo`. With `--quick`
   before the branch it leaves out the slow parts, to see early whether something written elsewhere compiles. What passed before with
   the same files isn't run again.
4. `scripts/merge.sh <branch> <files> <message file>`, on any computer, as the check's last line says. It squashes the branch into
   one commit on `main`, with the repository's owner as its author (their name there is fine, unlike in the code). If `main` or
   the branch has moved since the check, it refuses: go back to step 3, which then only runs what's affected. Never force-push
   `main`.

## Releases

Every new version follows docs/releasing.md: `scripts/new-version.sh X.Y.Z`, get it into `main`, then push the tag `vX.Y.Z`.
`.github/workflows/release.yml` builds and publishes it. Never upload a build by hand.

## Layout

```
Sources/Sidelong/
  App/       shell: @main app, dashboard window, menu bar, ModuleRegistry + ModuleCatalog. DashboardView has the
             buttons at the top, the dock at the bottom and between them StackView: the modules' `cards` as a pile, and behind
             them what's over, which StackHistory makes from their `work`. ModuleRegistry says what lies on it, PilePlan where.
             ClearedCards remembers the cards swiped away. SettingsView has the app's settings, with a page for each of the modules'
             `settings`, and Introduction what a new user sees first, with the modules' `introduction` as steps. SetupWindows has
             the windows of both, on a screen that shows this Mac; IntroPictures draws what the introduction shows.
             Feedback opens the forms in .github/ISSUE_TEMPLATE, filled in with what the settings show; the ids of their fields are in its links.
             SidePanel shows the same DashboardView at the screen's edge, on a sheet of glass; StatusItem is the menu-bar icon that opens it; AlertCenter shows the
             modules' `alerts` as notifications, each once (AlertLog), unless another app has told the user: no app may ask macOS
             whether another one is allowed to notify, so ShownNotification reads in the system's log what was shown. Updater installs new releases with Sparkle, only in release builds
             (docs/releasing.md); UpdateFlow is its logic, UpdateViews what it shows. NewCopy restarts the app when another account of the Mac
             installed a new version over it
  Core/      MonitorModule protocol, shared helpers (Fmt, AgentText, Trouble for when a failed reading is worth a line,
             OncePerTurn for work asked for many times in a row), the look (Theme, Components, TotalsCard, Glass, DayBars) — no
             module-specific code
    Workspace/      the other computers of the desk, shared by the modules through one WorkspaceStore (made in
                    ModuleCatalog): it finds them, pairs with Sidelong's agent on them (AgentConnection, encrypted with
                    NoiseLink) and keeps ~/.config/sidelong/workspace.json. WorkspaceRules decides when the workspace
                    moves and what goes along: one device, monitor or button moves everything. WorkspaceMember is the other
                    side: this Mac in another Mac's workspace, where it does what the agent does elsewhere (joined.json)
    Agents/         this account's AI coding sessions, shared by the modules through one AgentStore (made in
                    ModuleCatalog). AITool lists the tools, AgentSources their readers. ClaudeCodeSource
                    reads ~/.claude/sessions/<pid>.json, the transcript's tail and the session's child shell commands;
                    most others have no such file, so TranscriptSource takes their newest logs while their process runs, and
                    OpenSessions tells which of them are open, and LastAnswers keeps what a database said for when it's busy. Each has a TranscriptReader in Sources/, which also knows where the
                    tool keeps its files: AI Usage asks it. A reader whose tool does tell which process has a session (Copilot,
                    Grok, Cline, Vibe) sets `tellsProcess`.
                    A TranscriptReader says what waits for the user (`ask`) and what failed, as far as the tool writes that
                    down. For Codex's approvals CodexServer asks its background server for the state, and never for anything else
  Modules/   one folder per module; modules never import each other's types
    Displays/       brightness and contrast of the screens, which LevelStore reads and sets; LevelProfiles has what the user
                    chose, by day and by night. DeskLight is the one brightness of all of them, along which each
                    goes in its own way; with a screen that macOS dims, it's that one's (MacFollower). LevelKeys has the
                    shortcuts and the keyboard's brightness keys. Plus the workspace: WorkspaceSwitcher feeds the rules with what
                    this Mac (MacInputs, MacScreens, DDC) and the agents see, and does what they say. MonitorPort knows how to
                    select a monitor's input, also in the makers' own ways. WorkspaceSetup has the setup, on a page of the settings, with a picture of the
                    desk (DeskMap draws a Desk), and ComputerButtons the dock's buttons. MemberDevices does this Mac's part in
                    another Mac's workspace. The older way, until a computer is added (only with a
                    ~/.config/sidelong/displays.json, read by DisplaysSetup.swift): SharedMonitorSwitcher switches a monitor
                    shared with a PC. The monitor follows the keyboards and a Logitech mouse follows the monitor (HID++
                    CHANGE_HOST); which OS the PC runs is told by ping TTL. DDC talks to the monitors: DDCMessage has the
                    messages, AppleDDC sends them through macOS's private IOAVService, on an Intel Mac IntelDDC does.
                    HIDPP is how Logitech's devices and receivers talk, through a HIDChannel: LogiHost does it over Bluetooth,
                    LogiReceiver keeps a plugged-in receiver open.
                    Links: sidelong://<module id>/<path> (App/URLRouter.swift)
    Runtimes/       which agents work where: one row per user account per machine, with its live sessions: this
                    account's from AgentStore, the rest read-only through the CLIs inside Multica.app (its server
                    knows every machine's daemon) and Orca.app (this Mac, plus paired servers from
                    `orca environment list`). Names: the runtime's custom name in Multica, else system + user learned
                    from the folders its runs used. A session that Multica or Orca started is merged into their line.
                    Plain terminal sessions of other accounts aren't visible. RuntimeSources asks them all, and RuntimeRows makes
                    the rows of what they told. ClaudeProjectsClient adds the threads of
                    the user's Claude Projects (cloud) from an undocumented service (Core/ClaudeProjectsService, which AI Usage
                    asks too); off until the user turns it on, which a card offers once. CopilotCloud adds the tasks of GitHub's agent, through the GitHub CLI. PlatformStatus
                    sorts all of it by platform (AgentPlatform), for one PlatformCard each: closed, a picture of its agents that
                    suits the platform, open, a row for each group (a project, a Multica agent, an Orca bot, a tool's session).
                    Codex's sessions in the ChatGPT app are a platform of their own, by project. PlatformMarks has the marks and
                    PlatformPictures the closed pictures. What needs the user has a yellow card of its own (AgentQuestion), one for all threads of
                    a project, and what's done is on one violet card for all platforms. Inbox keeps both: until when a question
                    is put off, and which results the user hasn't seen to yet.
                    SessionWindow opens the window a session runs in, with Open on its card. If it needed the
                    user, it then is no longer yellow (SeenSessions). AgentHistory remembers when each agent worked in the last
                    week, on what, what it said at the end and when it waited for the user, because no tool tells: it only
                    knows what happened while Sidelong ran.
                    UsageStore.worked fills in the rest for this Mac, from the logs
    AIUsage/        tokens and plan limits of the AI coding tools. Logs/: one UsageLog per tool, which finds its files
                    through the tool's reader in Core/Agents; Limits/: one LimitsClient per tool with a plan; Accounts/: one UsageAccount
                    per service that counts what's in no log here (Claude Projects, Multica on other computers and accounts, the
                    whole account of Codex and Cursor), by day. UsageAccountStore keeps what they told. UsageStore says when all
                    of it is read, UsageTotals adds up the tokens, each only once (AccountReading.beyond)
    APICost/        usage and cost of API accounts: one CostService per provider (Anthropic, OpenAI, OpenRouter), and
                    CostTotals adds them up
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
2. Add an instance to `ModuleCatalog.make()` in `App/ModuleRegistry.swift`. The first ones
   lie nearer the front.
3. That's it: the shell gives it a menu-bar dropdown section, a slot in the menu-bar title (`menuBarText`), and an on/off
   toggle in the settings, under General.

What it shows are its `cards` (`Core/BoardCard.swift`): what's in front is decided by a card's rank. A card has two contents,
closed (its first lines) and open, and opens as the pile scrolls. What must always be in reach goes into `makeDock()`, and what
the user can set into its `settings`: pages of the settings window (`Core/SettingsPage.swift`), as sections of a `Form`. If a new
user has to choose or set up something, `introduction` is a step for it. It can always be skipped, and is in the settings too.

A module that knows who worked when returns that as `work` (`Core/WorkLog.swift`). The shell makes the cards of earlier agents
and days from it, except for the `lanes` that a card says it's about: that card shows their earlier work itself, with
`EarlierWork` (`Core/PieceList.swift`) and the lanes it finds in the environment. `Core/WorkHistory.swift` cuts a lane into
pieces and days.

A card leaves with a swipe to the right (`Core/Swipes.swift`), if its `swipe` says what that does: `clear` runs the module's own
action and gets back how to undo it, `hide` leaves it to the shell until the next day, or until the card has `news`. A card of
something that's going on has none and springs back. Rows can have it too, with `.swipeable`. The button at the pile's end brings
back all that's hidden. What a module cleared itself counts there if it says so with `hiddenCount` and `showHidden`. An offer that
the user declined doesn't: that's an answer, and the settings have it.

A module whose data takes a moment sets `isLoading` until its first reading is in (or has failed): at launch the pile waits for
all of them behind blank cards, so nothing on screen moves.

## Adding an AI tool or an API provider

Add the tool to `AITool` and its logo to `Core/ToolLogo.swift`, then whichever of these it has: a `UsageLog` (`UsageLogs.all`), a `LimitsClient`
(`LimitsClients.all`), a `UsageAccount` if its service tells the tokens of the whole account (`UsageAccounts.all`), a session source (`AgentSources.readers()`, and its Go twin in `agent/internal/sessions`). An API provider is a `CostService` (`CostServices.all`).
Views and stores need no change. A tool that isn't installed must cost nothing and show nothing. Test each reader with a
made-up file in `Tests/`: `swift test`.

## Conventions

- Settings keys are prefixed with the module id (`"<id>.something"`); app-wide keys use `"app."`.
- Keep `init` cheap. Start timers/watchers in `start()`, tear them down in `stop()`.
- Poll cheaply and back off. AI Usage only re-reads logs while an agent is running, and throttles its
  network calls. Run heavy work off the main actor.
- The window is one vertical column. It runs full screen on a portrait XENEON EDGE touchscreen
  (540×1920 pt, often at 130% UI scale), so lay modules out to fit ~380–540 pt wide and keep tap targets reasonable.
- There is one design, the pile. Don't add views, or a switch between any.
- Most urgent in front, at the bottom, which is the easiest to reach: agents that need the user, then what's done, the agents at
  work, limits and usage, and at the back what's over. What's left of a setup lies in front of all (`.setup`). The display buttons are docked
  below it and don't scroll away.
- Colors, fonts and shared controls come from `Core/Theme.swift` and `Core/Components.swift`. The dashboard is light or dark
  as macOS says, so every color has both: never write a plain `Color` in a view, and look at a change in both. Yellow only
  means that an agent needs the user, coral only that something is wrong or about to run out, green that an agent is running,
  and blue everything else that's on, selected or measured. A card's color follows from its rank (`Theme.Card`): a tint of
  these, or violet for what's finished. What's over is gray, in the window without a fill, so it never takes attention from what's going on.
- No clock and no date on the dashboard: the Mac has them. Times are how long something took or takes ("2h 11m"). Only
  an opened limit's details have times of day.
- Liquid Glass (`Core/Glass.swift`) is only for what floats over the dashboard and is pressed: the dock and the round buttons.
  Content stays solid. The side panel is one sheet of clear glass, and everything on it is solid, the dock and the buttons too
  (`isOnGlass`): nothing on glass is glass itself, and a see-through card is hard to read. Before macOS 26 the buttons are solid
  and the panel is frosted, so a change needs a look there too. Corners in corners run parallel (`Theme.Radius`).
- The state of agents is told by marks (`MarkCounts`), the same on every platform's card, each with a shape of its own besides
  its color. Orca's chats have speech bubbles for some of them. A mark has a number only where there are several, or in a card's first line, which has the totals.
- Words, the same everywhere: a platform (Claude Projects, Multica, Codex) has groups (a project, an agent, a bot), a group has
  pieces of work (a thread, a task, a session), and it runs on a computer. Never "machine" or "runtime" on screen.
- A gesture is never the only way: what a swipe does is also in the card's context menu and an accessibility action, and
  everything can be undone. Nothing opens because the pointer rests on it.
- Little text: one line per item, with icons and colors (`CountBadge`) instead of words that repeat them. No captions,
  explanations, section titles or "updated at" lines on screen: details open with a tap (tooltips don't work on the
  touchscreen), rare facts and actions go in a "…" menu (`MoreMenu`), settings and setups in the settings window. Only problems and things that
  need the user get a line of their own. No endless animations (a pulsing symbol redraws the window all the time).
- The settings window looks like macOS's own settings: a `Form` with system controls, where a section may have a title and a switch
  a line on what it does. The introduction is one picture, one title and one line per step. `SIDELONG_PICTURES=<folder> swift test
  --filter SetupPictures` draws all pages and steps, light and dark, from made-up data: look at them after a change.
- Window placement and full screen live in `App/MainWindowController.swift`: it opens full screen on the XENEON EDGE
  the first time (or, without one, the side panel is on and the window stays closed), then restores the window's frame
  and macOS (native) full screen at launch. SwiftUI disables native full screen for this window by default (the green
  button then only zooms); `.allowsNativeFullScreen()` on DashboardWindow turns it back on. Keep that.
- Updates: the private key that signs them is only in the secret `SPARKLE_PRIVATE_KEY` of the GitHub environment `release`
  and in its owner's Keychain, and so are the Developer ID certificate and the key for notarizing (scripts/apple-signing.sh).
  Never print them. Changing `Resources/update-key.txt` cuts every installed copy off from updates.
- Secrets: `Limits/`, `Accounts/` and `ClaudeProjectsService` read the logins the AI tools keep (Keychain or their own files), and
  send each one only to that tool's own service, through `PrivateRequest` (no redirects, no cookies). Never refresh,
  write or log them.
  API Cost keeps the keys the user pastes in in the login Keychain (`Core/Keychain.swift`), and sends each only to its
  provider. Never log them.
