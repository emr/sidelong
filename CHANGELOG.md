# Changelog

Each release gets a section here, newest first. The release workflow uses it as the release notes.

## Unreleased

- A new dashboard: a pile of cards with the one that needs you in front, at the bottom of the screen. Open it, or leave it for later, and the next one is in front. Behind it are your agents, your limits, your usage and your machines. The pile scrolls back in time: behind all that are today's earlier agents, with what they said at the end if their tool tells, then a card for each of the last six days. The cards open one after the other as you scroll, and show each piece of work, how long it took and how long it waited for you. The buttons for your computers and the brightness stay at the bottom of the screen.
- A card for each platform that runs your agents: Claude Projects, Multica, Orca, ChatGPT, Claude Code, Codex and every other tool. Closed, it shows how all of them are doing at a glance, and it opens to a row for each. Claude Projects are grouped by project, with the threads behind a tap, and several threads of a project that need you share one yellow card.
- More tools: Cursor, Kilo Code, Cline, Pi, Oh My Pi, Auggie, Devin, Mistral Vibe and Antigravity's CLI, version 2 of Grok Build, Codex and Work threads of the ChatGPT app by project, and GitHub Copilot in VS Code, in its own app and in the cloud. The cloud agent's tasks come from the GitHub CLI, if it's signed in.
- Codex, Copilot, Cursor, Grok Build, Kimi Code, Cline, Oh My Pi, Mistral Vibe and Antigravity tell when they're waiting for you, as Claude Code does. OpenCode, Kilo Code, Auggie, Devin, Cursor's new agent window and version 2 of Grok Build do when they ask a question. Sessions that stopped with an error say so, if their tool logs it.
- API keys, the AI tools that count and other options are behind the button at the top right, under their module. The switch for following the keyboard is in the … menu at the bottom.
- Each kind of card has its own color, so you see from across the room what's going on: yellow needs you, violet is finished, green is at work, blue is limits and usage, and coral is a limit that's about to stop you or something that went wrong. What's over is gray and stays in the background.
- Light and dark: Sidelong now follows your Mac's appearance, with a set of colors for each. On macOS 26 and later the dock and the round buttons are Liquid Glass, with the dashboard scrolling behind them, and the side panel is a sheet of it, through which your desktop shows around the cards.
- Workspace: if you have several computers at your desk, Sidelong finds them and guides you through adding them. Then a keyboard, a mouse, a shared monitor or a button in Sidelong moves everything to another computer. It needs Sidelong's agent on the other computers, for Linux and Windows. Another Mac runs Sidelong itself and joins. For LG monitors that ignore the standard command, it uses LG's own, and it knows the codes of several other makers, such as Samsung, Dell and BenQ. A monitor can also stay as it is. An existing `displays.json` keeps working until you add a computer.
- Logitech receivers: an Easy-Switch keyboard or mouse on a Logi Bolt, Unifying or Lightspeed receiver moves the workspace and comes along, as it does over Bluetooth. A device is no longer sent to a slot that it isn't paired with, where it would be lost until you press its button.
- Keyboards and mice of every brand: a USB switch (KVM) that takes a wireless receiver to another computer moves the workspace, a keyboard that calls itself something else on each computer (HHKB, NuPhy, Akko) counts as one, and Logitech's gaming mice on a cable, its older Bluetooth keyboards and Keychron's mice are recognized. Security keys and scanners are left alone.
- Agent Runtimes: the AI sessions on the other computers of your workspace.
- Updates inside the app: Sidelong looks for a new version once a day, and one click installs it and restarts.
- Several accounts on one Mac can share the Sidelong in Applications: when one of them updates it, it restarts by itself in the others.
- Displays: Sidelong now talks to your monitors itself, so you no longer need `m1ddc` or BetterDisplay. Two monitors of the same model each have their own levels, monitors that don't count to 100 get the right ones, and a slider only shows for what a monitor has. If one doesn't answer, Sidelong says what to do.
- Intel Macs: Sidelong now also runs on a Mac with an Intel processor.
- Side panel: without a XENEON EDGE, Sidelong slides in from the right edge of your screen. Click the menu-bar icon while the window is closed (a right-click shows the menu), rest the pointer at the edge, press ⌃⌥S, or open `sidelong://panel`. The pin keeps it open. It's on for new users without the monitor; everyone else can turn it on in the settings.
- Notifications when an agent needs you, when long work is done, when an agent stopped with an error, and when a limit is about to run out. A click opens the window the agent runs in. Sidelong stays silent about what another app has already told you, such as Claude, ChatGPT, Orca or your terminal, and while you're looking at the agent's app. On with the side panel, or turn them on in the settings, where you can also choose what each platform may tell.
- Agent Runtimes: Open on a yellow card brings you to the window its session runs in, and the card is no longer yellow until it needs you again. So does reading a question in a Claude Projects thread.
- With a XENEON EDGE, a dashboard you never moved opens there again after a restart. It could end up on another screen.
- While Sidelong starts, gray placeholders keep the place of what's still loading, so the dashboard no longer jumps around.
- Agent Runtimes: the threads of your Claude Projects, which run in the cloud. Off by default: a card on the dashboard offers to turn it on, and so do the settings.

## 1.0.0

First public release.

- Displays: brightness and contrast with day and night levels, and optional switching of a monitor shared with a PC. Works with m1ddc or BetterDisplay.
- Agent Runtimes: your AI coding sessions (Claude Code, Codex, Gemini CLI, Copilot CLI, OpenCode and more), and the Multica and Orca agents on every machine, in one list. The ones that need you are on top, in yellow.
- AI Usage: plan limits of Claude, Codex, Gemini, Copilot, Cursor, Grok and Kimi, with a warning when one will run out before it resets, and tokens by day, model and project.
- API Cost: usage and cost of Anthropic, OpenAI and OpenRouter accounts.
