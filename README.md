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

1. Download the zip from [Releases](https://github.com/emr/sidelong/releases), unzip it, and move Sidelong to Applications. That one copy is for every account on your Mac, each with its own settings and keys.
2. Open it. It's signed with a Developer ID and notarized by Apple, so macOS only asks once whether you want to open it.
3. In System Settings → Displays, rotate the XENEON EDGE to portrait. On first launch Sidelong opens on it in full screen.

The first time, a short introduction shows you around and asks what Sidelong needs to know: which of your AI tools it finds, whether there are other computers at your desk, and whether it may notify you. You can skip all of it. To see it again, open the settings and press Show Again under General.

No XENEON EDGE? Skip step 3: Sidelong opens as a [side panel](#side-panel).

When there's a new version, Sidelong shows it at the bottom: click Update, and it installs and restarts.

Or build it yourself with Xcode 16 or later: `./build.sh --install`. That copy doesn't update itself, and only Xcode 26 builds it with Liquid Glass.

## What it shows

A pile of cards, with what matters most in front, at the bottom of the screen where it's easiest to reach. The color says what a card is about: yellow needs you, violet is finished, green is at work, blue is limits and usage. What's over is gray.

<p align="center">
  <img src="docs/images/dashboard.png" alt="The dashboard in dark" width="45%">
  <img src="docs/images/dashboard-light.png" alt="The dashboard in light" width="45%">
</p>

- **What needs you** is in front, in yellow. For sessions on this Mac it has the command you're asked to allow, or the answers to choose from, if their tool tells. Open brings you to the window the agent runs in: in the Claude app, the ChatGPT app, Warp and Orca's bots that's the exact session, in other apps the window you used last. Later puts the next card in front. If the agent still waits after an hour, the card comes back, then after two, four and eight. Threads of the same Claude project share one card.
- **What's done** is behind that, on one violet card for all your agents: who finished what, what they said at the end if their tool tells, and what stopped with an error, also while your Mac slept. A result stays for up to 14 hours, until you open it, put it away, read the thread, close the terminal or give the agent new work. What ends within a minute of your last word doesn't count, because you were probably still there.
- **Agents** at work have a green card for each platform they run on, and it looks like that platform: your Claude projects with how their threads are doing, your Multica team on its computers, Orca's bots with their chats, the ChatGPT app's projects with their Codex and Work threads, and the sessions of Claude Code, Codex and the other tools with what each works on. The marks have the same colors on all of them: a yellow hand needs you, a coral triangle failed, a green dot works, and a violet check is finished. Orca's chats are speech bubbles. A green ring fills up as a thread gets through its checklist. Tap a row for what's behind it: a project shows its threads, a thread opens in Claude, and a session shows when it worked in the last two hours. The platforms where all is quiet share a card further back.
- **Limits:** each bar fills up as you use your plan, and the mark on it is how much of the time has gone. Past the mark, you're using it up faster than time passes: the bar turns coral there if it would run out before the reset, and the triangle says in how long. The round arrow is how long until the limit is fresh again.
- **Usage:** tokens by day, with your projects, models and tools, and what your API accounts cost.
- **Your computers**, if your agents run on several: which are offline, and how many work where.
- **Computers and brightness** are at the bottom, always in reach: a button for each computer of your [workspace](#several-computers-at-one-desk), with a mark when an agent works there or needs you, one [brightness](#brightness) bar for all screens, and the button that sets up the workspace.

**Swipe a card to the right** once you know what it says, like a notification: with a finger, with two fingers on a trackpad, or by dragging it with the mouse. A yellow card then waits for later, and a result is put away, also a single row of the card. Limits, usage and other facts are hidden until the next day, or until there's news, such as a limit that's about to run out. Undo at the top takes it back for a few seconds (⌘Z). After that, a small button below the cards, such as “3 hidden”, brings back everything that's hidden, also finished work and what you left for later. Cards of agents at work stay.

Scroll up to go back in time. Card after card slides out of the pile and opens on its way down, and closes when you scroll back. At the back is a card for what else was done today, then one for each of the last six days. A tap on a card scrolls to where you see all of it. An agent's row, once you tap it, also shows each piece of its work, how long it took, and how long it waited for you. A project's row does so for threads that are over by now. Sidelong only knows what happened while it ran, so this fills up as you go. A day's card shows who worked, and a tap on one of them shows on what, and what they said at the end if their tool tells. The arrow at the bottom right brings you back to now, and it's yellow when something there needs you. Three minutes after you last touched it, the pile goes back by itself.

Sidelong is light or dark, as you set your Mac. On macOS 26 and later the buttons are Liquid Glass, and the side panel is a sheet of it, through which your desktop shows around the cards.

The button at the top right opens the settings in a window of their own, and so does Settings in the menu of Sidelong's menu-bar icon. General has the side panel, how big everything on the dashboard is, and which modules are on. Each module has its page: add API keys, choose which AI tools count, turn your Claude Projects on or off, or set up your workspace.

| Module | Needs |
|---|---|
| Agents | Any AI tool below with sessions. Multica and Orca are optional, and add their agents on all your computers |
| AI Usage | Any AI tool below |
| API Cost | An Anthropic or OpenAI admin key, or an OpenRouter management key |
| Displays & Workspace | Nothing. Other monitors than Apple's need DDC/CI, which most have turned on, and a cable: it doesn't work over AirPlay or a DisplayLink dock. Can also [switch your whole desk](#several-computers-at-one-desk) |

Sidelong finds the AI tools you use by itself:

| Tool | Sessions | Tokens | Plan limits |
|---|:-:|:-:|:-:|
| Claude Code | ✓ | ✓ | ✓ |
| Codex, also in the ChatGPT app | ✓ | ✓ | ✓ |
| Gemini CLI | ✓ | ✓ | ✓ |
| GitHub Copilot: CLI, VS Code and app | ✓ | ✓ | ✓ |
| GitHub Copilot: cloud agent | ✓ | | |
| Grok Build | ✓ | ✓ | ✓ |
| Kimi Code | ✓ | ✓ | ✓ |
| Cursor, now the Grok Build app | ✓ | ✓ | ✓ |
| OpenCode, Kilo Code, Qwen Code, Amp, Droid, Goose | ✓ | ✓ | |
| Cline, Pi, Oh My Pi, Auggie, Devin, Mistral Vibe, Antigravity CLI | ✓ | | |

Not every tool tells when a session is waiting for you. Claude Code, Codex, Copilot, Cursor, Grok Build, Kimi Code, Cline, Oh My Pi, Mistral Vibe and Antigravity do. OpenCode, Kilo Code, Auggie, Devin, Cursor's new agent window and version 2 of Grok Build do when they ask a question, but not when they wait for your permission. Neither does Codex in an editor or in the ChatGPT app: only its terminal version lets Sidelong ask for that. The others show as working or done, and Gemini CLI, Qwen Code, Amp, Droid, Goose, Devin and Cursor don't tell of errors either. Of version 2 of Grok Build, tokens aren't counted yet.

Tokens come from the tools' logs on your Mac. What's used elsewhere is in none of them, so Sidelong adds what these services count: Claude Projects, if you turned them on under Agents; Multica, for your agents on other computers and in other accounts; and Codex, for all that your account used, and Cursor too, unless its version encrypts its login. Claude Projects only tell how much each project has used so far. Sidelong counts from there, and spreads what was used before over the days its threads were active. What Claude Code uses directly on another computer is only in its plan limits, which always count everything.

The chats of ChatGPT and the projects they're in are only on OpenAI's servers, which let no other app read them. What the ChatGPT app does on your computer is what Sidelong shows: its Codex and Work threads, by project. The tasks of Copilot's cloud agent come from the [GitHub CLI](https://cli.github.com), if it's installed and signed in.

The threads of your [Claude Projects](https://code.claude.com/docs/en/claude-projects) run in Claude's cloud. If you're signed in to Claude Code, Sidelong offers once to show them, on a card. Later, turn them on in the settings, under Agents. It's off by default, because it sends Claude Code's login to a service that Anthropic hasn't documented and that can stop working at any time, and [Anthropic's terms](https://code.claude.com/docs/en/legal-and-compliance) reserve that login for its own apps. The login runs out after a while and only Claude Code renews it, so use Claude Code now and then.

## Several computers at one desk

The introduction shows how it works and asks whether there are other computers at your desk. If you say yes, Sidelong looks for them on your network. Later, press Workspace at the bottom of the dashboard, or open Workspace in the settings. Once there is a workspace, the button at the bottom has only its icon, next to the brightness bar. The setup shows how far you are with your computers, your monitors, and your keyboards and mice, and guides you through the rest. What's left to do is on the dashboard too, in case the monitor with the settings goes to another computer on the way.

1. For each Linux or Windows computer you add, Sidelong shows one command to run there, which installs Sidelong's agent. For another Mac, open Sidelong on it too, go to Workspace in its settings, look for your computers there, and press Join next to your main Mac's name. The main Mac is the one you set up the rest on, and that shows everything. Check that both screens show the same code. If your Mac's firewall blocks all incoming connections, Sidelong connects to that computer instead, and the command opens a port for it in that computer's firewall (TCP 24812). On a Windows PC with several accounts, the command offers to install the agent for all of them, because Windows shows keyboards, mice and monitors only to the account that's on the screen. Your Mac then shows the AI sessions of whichever account that is, and each account can change which Mac the PC belongs to, so they have to trust each other.
2. Sidelong finds out which monitors are connected to both computers, and learns their inputs. Some monitors tell another code than the one that selects an input: then Sidelong tries the others once. If a monitor doesn't tell its input, or still doesn't switch, Sidelong asks which input the computer is plugged into. For LG monitors that ignore the standard command, it uses LG's own. A Windows PC can only send that with an NVIDIA or AMD graphics card.
3. A picture of your desk shows which computer each shared monitor, keyboard and mouse is on now, and what you still have to do once. Dashed means that Sidelong can't switch it to every computer yet. Faded means that it isn't connected now, or that you left it out. Tap a monitor, keyboard, mouse or other computer for its menu. There you can also leave a monitor out, so it stays as it is.
4. Below, under When You Switch, you see what starts a switch, what comes along, and what you have to switch yourself.

From then on, everything moves together. When you switch a keyboard or mouse to another computer, switch a shared monitor, or press a computer's button in Sidelong, the shared monitors and every Logitech Easy-Switch device go to that computer. Other keyboards and mice can start a switch, but software can't move them, so Sidelong lists the ones that stayed behind. If a keyboard always stays with one computer, you can let typing on it switch the desk: tap it in the setup. A USB switch (KVM) that takes a keyboard, a mouse or their wireless receiver to another computer moves the desk too. Easy-Switch devices can be on Bluetooth, or on a Logi Bolt, Unifying or Lightspeed receiver.

Your agents' cards then also show the AI sessions on those computers. When one of them needs you, its yellow card has a button that brings you to that computer. On another Mac, Sidelong shows the same buttons, so you can switch the desk from there too. It shows only its own AI sessions.

Sidelong's agent on the other computers doesn't update itself: when it's older than Sidelong, the workspace's button has an arrow, and the setup shows the command to run there again.

To take a computer out, tap it in the setup and choose Remove. That leaves the agent on it, which then waits until you add the computer again. To take the agent off too, run `curl -fL https://github.com/emr/sidelong/raw/main/agent/install.sh | sh -s -- --uninstall` on Linux.

## Brightness

Drag the bar at the bottom of the screen to make all your screens brighter or darker. A tap on it shows a bar for each. Set a screen there once, as you like it next to the others, and from then on it goes along with them from there, also if you set it with its own buttons. Its contrast is behind the button next to it.

- **On a MacBook, an iMac or with Apple's monitor**, the other monitors follow that screen. So the brightness keys, Control Center and the light sensor work for all of them. Turn that screen all the way down, and all of them go dark together. To turn off only the Mac's own screen, tap the bar at the bottom and drag the one for that screen all the way down: the others stay on. You can turn the following off in the settings, under Displays.
- **On a Mac with other monitors only**, the keyboard's brightness keys do nothing in macOS. With Sidelong they change the monitor the pointer is on, or all with ⇧. That needs Input Monitoring: if you've allowed it for your workspace, the keys work already, otherwise turn them on in the settings. There you can also turn them off, for example if another app uses them. Sidelong only sees keys like those for brightness and sound, not what you type.
- **On every Mac**, ⌃⌥, and ⌃⌥. make the screen the pointer is on darker and brighter, or all with ⇧. They need no permission. On a French keyboard, where the full stop needs Shift, it's ⌃⌥; instead of ⌃⌥. (the settings show yours). They're off while VoiceOver is on, which uses the same keys.
- **From other apps** such as Shortcuts or a Stream Deck: `open -g sidelong://displays/brightness/+10`, `-10` or `60`, for all screens, or with `/pointer` at the end for the one the pointer is on.

While Night Shift is on, Sidelong remembers its own levels, so your monitors can be darker in the evening.

## Side panel

Rest the pointer at the right edge of the screen, or press ⌃⌥S. A click on Sidelong's icon in the menu bar shows the menu while its window is open. While the window is closed, the click opens the panel, and a right-click shows the menu. The panel closes when you click elsewhere, when you press Esc or ⌃⌥S, or when the pointer that opened it leaves (Esc works after a click in it). The pin keeps it open, and a click in the settings leaves it open too. Turn the panel on or off in the settings, under General.

The panel doesn't replace macOS's Notification Center, which no app can. To open it with a trackpad gesture, let an app such as BetterTouchTool run `open -g sidelong://panel`.

## Notifications

Sidelong tells you when an agent needs you, when work that took more than five minutes is done, when an agent stopped with an error, and when a plan limit is about to run out. Click a notification to open the agent's window, or choose Later, like on its card. When you've answered, the notification goes away by itself.

You hear of everything once. Many of the tools have notifications of their own, but whether they show them depends on the tool, the terminal and macOS. So Sidelong waits a few seconds and looks in your Mac's log whether the agent's app or its terminal has notified you meanwhile. If so, it stays silent. In an account that isn't an administrator, macOS doesn't show the log: then Sidelong gives the apps that usually notify you, such as Claude, ChatGPT and Orca, two minutes. In the settings, under Notifications, you can turn them on or off, and choose for each platform whether Sidelong always notifies you, never, or only when its app doesn't. While you have the agent's app in front, a question waits for up to two minutes, and finished work isn't announced.

## Privacy

There is no tracking and no Sidelong server. Once a day and at launch, Sidelong asks GitHub whether there's a new version; you can turn that off in the settings. Sessions and tokens are read from the tools' own files on your Mac, and whether Codex waits for you from the server it runs there itself. Plan limits, and the tokens that a whole Codex or Cursor account used, are read with the login each tool already keeps, which is sent only to that tool's own service, mostly through undocumented endpoints that may change. The tasks of Copilot's cloud agent are read by the GitHub CLI with its own login, which Sidelong doesn't see; if it's installed, you can turn that off in the settings. Your Claude Projects and the tokens they used, if you turn them on, are read with Claude Code's login; the answers include what you wrote in the threads, but Sidelong keeps only titles, icons, states, times and how far a checklist is, in memory. For the history, Sidelong saves on your Mac which agents worked in the last 7 days, when, in which projects, the titles of what they worked on, how long they waited for you, what they said last (at most 300 characters), and which questions and results you've seen to, but nothing that the Claude Projects service answered, except the projects' names and ids and how many tokens each used, by day and in all. It also saves how many tokens Multica, Codex and Cursor counted each day, and for which models. What a yellow card shows beyond the one-line summary, which is a longer command or the answers to choose from, is only shown, never saved or sent. With notifications on, macOS gets the title and what the agent asks or said last, and shows them in Notification Center. Sidelong then reads from your Mac's log when other apps showed a notification, not what was in it. In a [workspace](#several-computers-at-one-desk), your Mac and your other computers connect directly over your own network, encrypted. They send the names of monitors, keyboards and mice, and titles, folders and one-line summaries of AI sessions, but never whole conversations or which keys you press. To turn a tool off, open the settings, under AI Usage. API keys you add stay in your Keychain and are sent only to their provider. Sidelong sends no feedback itself: it opens a form on GitHub in your browser, and you submit it there. The link to a problem's form has what the settings showed you before, unless you turn that off: the versions of Sidelong and macOS, whether you built Sidelong yourself, the kind of processor, whether the side panel is on, and which modules are.

## Feedback

Does something not work, or is something missing? Choose Send Feedback in the menu of Sidelong's menu-bar icon, or [report it on GitHub](https://github.com/emr/sidelong/issues/new/choose), as a problem or an idea. You need a GitHub account, and everyone can read what you write, so leave out names, keys and projects that others shouldn't see, also in screenshots.

## License

[MIT](LICENSE). Updates are installed by [Sparkle](https://sparkle-project.org). The logos of the AI tools are trademarks of their owners, as drawn by [Lobe Icons](https://github.com/lobehub/lobe-icons). Not affiliated with Corsair or any of the tools it reads.
