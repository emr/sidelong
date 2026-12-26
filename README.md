<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/logo-dark.svg">
    <img src="docs/images/logo-light.svg" alt="Sidelong" width="320">
  </picture>
</p>

A macOS dashboard for the **Corsair XENEON EDGE**, standing in portrait next to your main screen. It shows your running coding agents, their usage and plan limits, API cost, and display controls. Without that monitor, it slides in from the right edge of your screen as a side panel.

<p align="center">
  <a href="docs/images/dashboard.png"><img src="docs/images/workspace.jpg" alt="A desk with a XENEON EDGE standing in portrait next to the main screen, running Sidelong with made-up data" width="100%"></a>
  <br><sub>The dashboard in full size: <a href="docs/images/dashboard.png">dark</a> or <a href="docs/images/dashboard-light.png">light</a>.</sub>
</p>

## Install

You need a Mac with macOS 14 or later, with Apple silicon or an Intel processor.

1. Download the zip from [Releases](https://github.com/emr/sidelong/releases), unzip it, and move Sidelong to Applications.
2. Open it. The app isn't notarized by Apple, so macOS blocks it the first time: allow it in System Settings → Privacy & Security → Open Anyway.
3. In System Settings → Displays, rotate the XENEON EDGE to portrait. On first launch Sidelong opens on it in full screen.

No XENEON EDGE? Skip step 3: Sidelong opens as a [side panel](#side-panel).

When there's a new version, Sidelong shows it at the bottom: click Update, and it installs and restarts. macOS may then ask you to allow Input Monitoring again, because the app isn't signed with an Apple certificate.

Or build it yourself with Xcode 16 or later: `./build.sh --install`. That copy doesn't update itself, and only Xcode 26 builds it with Liquid Glass.

## What it shows

Switch between three views at the top. They show the same things in different ways, and the buttons for your computers and the brightness stay at the bottom of each.

<p align="center">
  <img src="docs/images/dashboard.png" alt="The Line view" width="32%">
  <img src="docs/images/day.png" alt="The Day view" width="32%">
  <img src="docs/images/stack.png" alt="The Stack view" width="32%">
</p>

### Line

The line down the middle is now. Left of it is what has been: when each agent worked in the last two hours, and what you used day by day. Right of it is what's happening and what's left.

- **Agents** that need you come first, in yellow: tap one to open the window it runs in, and it goes back into the list until it needs you again. In the Claude app, Warp and Orca's bots that's the exact session, in other apps the window you used last. A green bar that touches the line is an agent at work. Sidelong only knows what happened while it ran, so the left side fills up as you go. An agent that finished leaves the list after half an hour.
- **Limits:** each bar is the whole time until the reset, and slides left as it passes. What you used fills it from the left. Past the line, you're using it up faster than time passes: the bar turns coral there if it would run out before the reset.
- **Usage:** a bar per day, then your projects. Tap the chart for models, tools and other ranges, or a project to count only that one. The API cost is in the … menu above it.
- **Computers and brightness** are the buttons at the bottom. The … menu there sets up your workspace.

Tap a row for its details. Each section's … menu has its options, and Collapse.

### Day

A calendar, in which the line across is now. Above it is a column per agent: green while it works, darker once a turn is over, yellow while it waits for you. Choose the last 3 hours, the last 8, or the whole day. Tap a column to see what the agent worked on and for how long. For this Mac, the tools' own logs fill in what happened before Sidelong was opened. Below the line is what needs you, and then when each limit starts over or runs out.

### Stack

A pile of cards, with what needs you in front: open it, or press Later and the next card is in front. Behind it are the agents that finished in the last half hour, which you can put away once you've read them, then the ones at work, and then your limits and usage.

Scroll up to go back in time. Card after card slides out of the pile and opens on its way down, and closes when you scroll back. Behind the usage are today's other agents, with what they said at the end if their tool tells, then a card for each of the last six days. A tap on a card scrolls to it. An agent's card shows each piece of its work, how long it took, and how long it waited for you. A day's card shows who worked, and a tap on one of them shows on what. The arrow at the bottom right brings you back to now, and it's yellow when something there needs you. Three minutes after you last touched it, the pile goes back by itself.

Sidelong is light or dark, as you set your Mac. On macOS 26 and later the buttons are Liquid Glass.

Turn modules on or off with the button at the top right.

| Module | Needs |
|---|---|
| Agent Runtimes | Any AI tool below with sessions. Multica and Orca are optional, and add their agents on all your machines |
| AI Usage | Any AI tool below |
| API Cost | An Anthropic or OpenAI admin key, or an OpenRouter management key |
| Displays | Nothing for the built-in screen and Apple monitors, or on an Intel Mac. [`m1ddc`](https://github.com/waydabber/m1ddc) or [`betterdisplaycli`](https://github.com/waydabber/betterdisplaycli) for other monitors on Apple silicon. Can also [switch your whole desk](#several-computers-at-one-desk) |

Sidelong finds the AI tools you use by itself:

| Tool | Sessions | Tokens | Plan limits |
|---|:-:|:-:|:-:|
| Claude Code | ✓ | ✓ | ✓ |
| Codex | ✓ | ✓ | ✓ |
| Gemini CLI | ✓ | ✓ | ✓ |
| GitHub Copilot CLI | ✓ | ✓ | ✓ |
| Grok Build | ✓ | ✓ | ✓ |
| Kimi Code | ✓ | ✓ | ✓ |
| Cursor | | | ✓ |
| OpenCode, Qwen Code, Amp, Droid, Goose | ✓ | ✓ | |

Only Claude Code tells when a session is waiting for your permission. The other tools show as working or done.

The threads of your [Claude Projects](https://code.claude.com/docs/en/claude-projects) run in Claude's cloud. To add them to the list, turn on Claude Projects in the … menu above the agents in the Line view. It's off by default, because it sends Claude Code's login to a service that Anthropic hasn't documented and that can stop working at any time, and [Anthropic's terms](https://code.claude.com/docs/en/legal-and-compliance) reserve that login for its own apps. The login runs out after a while and only Claude Code renews it, so use Claude Code now and then.

## Several computers at one desk

On first launch, Sidelong asks whether there are other computers at your desk and looks for them on your network. Later, use the … menu at the bottom of the screen → Set Up Workspace. It guides you through the rest:

1. For each Linux or Windows computer you add, Sidelong shows one command to run there, which installs Sidelong's agent. For another Mac, open Sidelong on it too, set up the workspace there, and press Join next to your main Mac's name. The main Mac is the one you set up the rest on, and that shows everything. Check that both screens show the same code. If your Mac's firewall blocks all incoming connections, Sidelong connects to that computer instead, and the command opens a port for it in that computer's firewall (TCP 24812).
2. Sidelong finds out which monitors are connected to both computers, and learns their inputs. Some monitors tell another code than the one that selects an input: then Sidelong tries the others once. If a monitor doesn't tell its input, or still doesn't switch, Sidelong asks which input the computer is plugged into. For LG monitors that ignore the standard command, it uses LG's own. A Windows PC can only send that with an NVIDIA or AMD graphics card.
3. A picture of your desk shows which computer each shared monitor, keyboard and mouse is on now, and what you still have to do once. Dashed means that Sidelong can't switch it to every computer yet. Faded means that it isn't connected now. Tap a monitor, keyboard, mouse or other computer for its menu.
4. Under the picture you see what starts a switch, what comes along, and what you have to switch yourself.

From then on, everything moves together. When you switch a keyboard or mouse to another computer, switch a shared monitor, or press a computer's button in Sidelong, the shared monitors and every Logitech Easy-Switch device go to that computer. Other keyboards and mice can start a switch, but software can't move them, so Sidelong lists the ones that stayed behind. If a keyboard always stays with one computer, you can let typing on it switch the desk: tap it in the setup. Connect Easy-Switch devices over Bluetooth, not through a Logi Bolt or Unifying receiver: a receiver doesn't tell that its mouse has left.

The list of agents then also shows the AI sessions on those computers. On another Mac, Sidelong shows the same buttons, so you can switch the desk from there too. With Apple silicon, that Mac needs `m1ddc` or `betterdisplaycli` too. It shows only its own AI sessions.

## Side panel

Rest the pointer at the right edge of the screen, or press ⌃⌥S. A click on Sidelong's icon in the menu bar shows the menu while its window is open. While the window is closed, the click opens the panel, and a right-click shows the menu. The panel closes when you click elsewhere, when you press Esc or ⌃⌥S, or when the pointer that opened it leaves (Esc works after a click in it). The pin keeps it open. When an agent needs you, you get a notification: click it to open the agent's window. Turn both on or off with the button at the top right.

The panel doesn't replace macOS's Notification Center, which no app can. To open it with a trackpad gesture, let an app such as BetterTouchTool run `open -g sidelong://panel`.

## Privacy

There is no tracking and no Sidelong server. Once a day and at launch, Sidelong asks GitHub whether there's a new version; you can turn that off in the settings. Sessions and tokens are read from the tools' own files on your Mac. Plan limits use the login each tool already keeps, which is sent only to that tool's own service, mostly through undocumented endpoints that may change. So does the Claude Projects list, if you turn it on; its answers include what you wrote in the threads, but Sidelong keeps only titles, states and times, in memory. For the Day and Stack views, Sidelong saves on your Mac which agents worked in the last 7 days, when, in which projects, the titles of what they worked on, how long they waited for you, and what they said last (at most 300 characters), but nothing that the Claude Projects service answered. With notifications on, macOS gets the title and what the agent asks, and shows them in Notification Center. In a [workspace](#several-computers-at-one-desk), your Mac and your other computers connect directly over your own network, encrypted. They send the names of monitors, keyboards and mice, and titles, folders and one-line summaries of AI sessions, but never whole conversations or which keys you press. To turn a tool off, use the … menu above the usage. API keys you add stay in your Keychain and are sent only to their provider.

## License

[MIT](LICENSE). Updates are installed by [Sparkle](https://sparkle-project.org). Not affiliated with Corsair or any of the tools it reads.
