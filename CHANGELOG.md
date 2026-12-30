# Changelog

Each release gets a section here, newest first. The release workflow uses it as the release notes.

## 1.1.0

New here? Download `Sidelong-1.1.0.zip`, unzip it and move Sidelong to Applications. It needs macOS 14 or later.

- **Introduction:** new users see in a few steps what the cards mean and where the dashboard is, which of their AI tools Sidelong found, how a workspace works, and are asked whether it may notify them. Everything in it can be skipped. It doesn't open by itself after an update: to see it, open the settings and press Show Again under General.
- **Settings in a window of their own**, with a page for each module. The button at the top right opens it, and so do Settings in the menu of the menu-bar icon and the shortcut `⌘,`. Refresh is no longer in the settings: press `⌘R`, or choose it in that menu.
- **Workspace setup:** it's a page of the settings now, which shows how far you are, your desk, what's left to do and what moves when you switch. Keep that page open until you're done. Meanwhile, what's left is on the dashboard too, in case the monitor with the settings goes to another computer on the way.
- **Linux and Windows computers in your workspace:** after the update, the Workspace button has an arrow, because Sidelong's agent on them is still the one from 1.0.0. It keeps working, and nothing in it has changed. To make the arrow go away, open Workspace in the settings, press Update, and run the command it shows on that computer.
- **Tokens used elsewhere count too:** those of your Claude Projects, if you turned them on, of Multica's agents on your other computers and in your other accounts, and all that your Codex account used, which hasn't been tried with a real account yet. So your totals can go up, also for the last 30 days. Sidelong asks these services with the logins it already used before. To leave a tool out, turn it off in the settings, under AI Usage. The Claude Projects service only tells totals, so the days before Sidelong first asks it are an estimate. What Claude Code uses directly on another computer is still only in its plan limits.
- **Feedback:** a page of the settings, which Send Feedback in the menu of the menu-bar icon opens too. From there your browser opens a form on GitHub for a problem or an idea. The page shows what Sidelong fills in before that, and you can leave it out.

## 1.0.0

First public release. It needs macOS 14 or later, on Apple silicon or Intel. Download `Sidelong-1.0.0.zip`, unzip it and move Sidelong to Applications. The `sidelong-agent` files are for other computers, and Sidelong shows the command that installs them. The app is signed with a Developer ID and notarized by Apple.

- **Dashboard:** a pile of cards with the one that needs you in front, made for the Corsair XENEON EDGE in portrait. Yellow needs you, violet is finished, green is at work, blue is limits and usage, and coral is something wrong or about to run out. Scroll back for what was done today and in the last six days. Swipe a card away once you know what it says; Undo, or the button below the cards, brings it back. It follows your Mac's light or dark appearance, with Liquid Glass on macOS 26 and later.
- **Side panel:** without that monitor, Sidelong slides in from the right edge of your screen. Click the menu-bar icon, rest the pointer at the edge, press ⌃⌥S, or open `sidelong://panel`.
- **Agents:** a card for each platform that runs your AI agents: Claude Code, Claude Projects, Codex, ChatGPT, GitHub Copilot, Cursor, Gemini, OpenCode, Multica, Orca and many more. You see which ones work, which wait for you and what they ask, and what they finished, as far as their tools tell. Open brings you to the window a session runs in. Claude Projects are off until you turn them on.
- **Notifications** when an agent needs you, finished long work or stopped with an error, and when a limit is about to run out. Sidelong stays silent about what another app has already told you. They're on with the side panel; otherwise turn them on in the settings.
- **AI Usage:** the plan limits of your AI tools, with a warning when one will run out before it resets, and tokens by day, model and project.
- **API Cost:** usage and cost of Anthropic, OpenAI and OpenRouter accounts.
- **Displays:** one brightness bar for all your screens, with day and night levels, also from the keyboard. Sidelong talks to your monitors itself, so it needs no other tool.
- **Workspace:** with several computers at one desk, a keyboard, a mouse, a shared monitor or a button in Sidelong takes the desk to another computer: the shared monitors switch, and Logitech Easy-Switch devices come along. It needs Sidelong's agent on the others, for Linux and Windows; another Mac runs Sidelong itself and joins. Two monitors of the same model, and the brightness of a monitor that two Macs share, haven't been tried on a real desk yet.
- **Updates:** Sidelong looks for a new version once a day, and one click installs it and restarts.
