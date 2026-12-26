# Changelog

Each release gets a section here, newest first. The release workflow uses it as the release notes.

## Unreleased

- Three views, with a switch at the top. **Line** is the dashboard along the line that is now. **Day** is a calendar: a column per agent shows when it worked in the last 3 hours, 8 hours or the whole day, and below the line you see when your limits start over or run out. A tap on a column tells what the agent worked on. **Stack** is a pile of cards with the one that needs you in front. Open it, or leave it for later, and the next one is in front. Finished work stays there for half an hour, or until you put it away. The pile scrolls back in time: behind your limits and usage are today's earlier agents, with what they said at the end if their tool tells, then a card for each of the last six days. The cards open one after the other as you scroll, and show each piece of work, how long it took and how long it waited for you.
- The clock at the top is gone, and a limit that runs out early says how long it lasts ("Out in 1d 15h") instead of the day and time, which are in its details.
- A new dashboard, built around one line that is now. Left of it you see when each agent worked in the last two hours and what you used day by day, right of it what's happening and what's left. A limit's bar slides under the line as time passes, so you see at a glance whether it lasts. The buttons for your computers and the brightness stay at the bottom of the screen. Section titles are gone: their options, the API cost and Collapse are in the … menus. The switch for following the keyboard is in the … menu at the bottom.
- Light and dark: Sidelong now follows your Mac's appearance, with a set of colors for each. On macOS 26 and later the dock and the round buttons are Liquid Glass, with the dashboard scrolling behind them. The side panel lets what's behind it shine through a little.
- Workspace: if you have several computers at your desk, Sidelong finds them and guides you through adding them. Then a keyboard, a mouse, a shared monitor or a button in Sidelong moves everything to another computer. It needs Sidelong's agent on the other computers, for Linux and Windows. Another Mac runs Sidelong itself and joins. For LG monitors that ignore the standard command, it uses LG's own. An existing `displays.json` keeps working until you add a computer.
- Agent Runtimes: the AI sessions on the other computers of your workspace.
- Updates inside the app: Sidelong looks for a new version once a day, and one click installs it and restarts.
- Intel Macs: Sidelong now also runs on a Mac with an Intel processor, and controls its monitors without `m1ddc`.
- Side panel: without a XENEON EDGE, Sidelong slides in from the right edge of your screen. Click the menu-bar icon while the window is closed (a right-click shows the menu), rest the pointer at the edge, press ⌃⌥S, or open `sidelong://panel`. The pin keeps it open. It's on for new users without the monitor; everyone else can turn it on in the settings.
- Notifications when an agent needs you. A click opens the window it runs in. On with the side panel, or turn them on in the settings.
- Agent Runtimes: a tap on a yellow card opens the window its session runs in, and the card goes away until it needs you again. So does reading a question in a Claude Projects thread. The arrow on the card shows the details.
- While Sidelong starts, gray placeholders keep the place of what's still loading, so the dashboard no longer jumps around.
- Agent Runtimes: the threads of your Claude Projects, which run in the cloud. Off by default: turn it on in the menu next to Working.

## 1.0.0

First public release.

- Displays: brightness and contrast with day and night levels, and optional switching of a monitor shared with a PC. Works with m1ddc or BetterDisplay.
- Agent Runtimes: your AI coding sessions (Claude Code, Codex, Gemini CLI, Copilot CLI, OpenCode and more), and the Multica and Orca agents on every machine, in one list. The ones that need you are on top, in yellow.
- AI Usage: plan limits of Claude, Codex, Gemini, Copilot, Cursor, Grok and Kimi, with a warning when one will run out before it resets, and tokens by day, model and project.
- API Cost: usage and cost of Anthropic, OpenAI and OpenRouter accounts.
