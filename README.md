<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/logo-dark.svg">
    <img src="docs/images/logo-light.svg" alt="Sidelong" width="320">
  </picture>
</p>

A macOS dashboard for the **Corsair XENEON EDGE**, standing in portrait next to your main screen. It shows your running coding agents, Claude usage and limits, API cost, and display controls. It is made for this monitor only.

<p align="center"><img src="docs/images/dashboard.png" alt="Sidelong on a XENEON EDGE, with made-up data" width="360"></p>

## Install

You need a Mac with Apple silicon and macOS 14 or later.

1. Download the zip from [Releases](https://github.com/emr/sidelong/releases), unzip it, and move Sidelong to Applications.
2. Open it. The app isn't notarized by Apple, so macOS blocks it the first time: allow it in System Settings → Privacy & Security → Open Anyway.
3. In System Settings → Displays, rotate the XENEON EDGE to portrait. On first launch Sidelong opens on it in full screen.

Or build it yourself with Xcode 16 or later: `./build.sh --install`

## What it shows

Turn sections on or off behind the gear.

| Section | Needs |
|---|---|
| Displays | [`m1ddc`](https://github.com/waydabber/m1ddc) for external screens. Can also [switch a monitor shared with a PC](docs/shared-monitor.md) |
| Agent Runtimes | Claude Code. Multica and Orca are optional, and add their agents on all your machines |
| Claude Usage | Claude Code |
| Anthropic API | An Admin API key |

## Privacy

There is no tracking and no Sidelong server. Claude usage is read from Claude Code's files on your Mac. Plan limits use Claude Code's login from your Keychain, which is sent only to api.anthropic.com, through an undocumented endpoint that may change. Your Admin API key stays in your Keychain and is sent only to api.anthropic.com.

## License

[MIT](LICENSE). Not affiliated with Corsair or Anthropic.
