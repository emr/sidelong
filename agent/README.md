# The agent

Runs on the other computers of a desk, on Linux or Windows, so Sidelong on the Mac can include them. Another Mac runs Sidelong itself, which speaks the same protocol (Core/Workspace/WorkspaceMember.swift). You don't need to read this to use it: Sidelong shows the command to run.

It tells Sidelong about this computer's monitors, keyboards, mice and AI agents, and switches a monitor's input or a Logitech Easy-Switch device when Sidelong asks. It sends one-line summaries of the AI sessions, never transcripts. It never tells which key was pressed, and only watches a keyboard that you chose in Sidelong. On Windows each account keeps a short log, `%APPDATA%\sidelong-agent\agent.log`.

Windows only shows the keyboards, mice and monitors to the account that's on the screen. So if a PC has several accounts, `install.ps1` offers to install for all of them, in `Program Files`. They share their settings in `%ProgramData%\sidelong-agent`, where every account of the PC can read and change them, because the PC is one computer to the Mac. So the Mac shows the AI sessions of whichever account is on the screen, and whoever can use the PC can also pair it with another Mac: install it for all accounts only if they trust each other. The agent of the account on the screen does the work, and the others rest until it's their turn (`internal/seat`). An agent that's alone but in the background stays connected and reports no devices. The agent starts when an account signs in, so one that was signed in during the install has to sign out and in again. An agent that an account had for itself retires when there's one for all.

To remove it on Windows, run `uninstall.ps1` in its folder with `powershell -ExecutionPolicy Bypass -File`: `%LOCALAPPDATA%\Programs\sidelong-agent`, or `%ProgramFiles%\Sidelong agent` if it's there for all accounts, which needs an administrator. The other accounts keep their logs. On Linux, run the install command again with `--uninstall` in place of the address.

- `./build.sh` builds it for every system. `go test ./...` tests it.
- `internal/link` is the connection, `internal/monitor`, `internal/input` and `internal/sessions` are what it reads, and `internal/seat` tells whose turn it is.
- `install.sh` and `install.ps1` install it. To try your own build: `SIDELONG_AGENT=../build/agent/sidelong-agent-linux-amd64 ./install.sh`.

## Protocol

The agent connects to Sidelong on TCP port 24811, which it finds as `_sidelong._tcp` over Bonjour, unless `join` gets the Mac's address. If the Mac's own firewall lets nothing in, `join --wait` turns that around: the agent listens on TCP port 24812 and announces itself as `_sidelong-agent._tcp`, with `id`, `address` and, while it's joining, `join=1` in its text, and Sidelong connects to it. Another Mac that waits like this leaves out `address`, because macOS finds it by its service. Everything after that is the same. The connection is `Noise_XX_25519_AESGCM_SHA256` with the prologue `sidelong-agent/1`. Each frame is a two-byte length and a Noise message, whose first byte is 1 when the JSON message goes on in the next frame. A message is an object with a `type`. Both sides send a `ping` every few seconds, and give up after 20 seconds of silence.

| From | Message | Meaning |
|---|---|---|
| agent | `hello` | Name, system, user and version. When pairing, also a commitment to a random number |
| Mac | `pair` | An unknown agent: the Mac's name and random number |
| agent | `reveal` | The agent's random number. Both screens now show the same six digits, unless someone is in between |
| agent | `confirm` | The person said yes on this side |
| Mac | `welcome` | Paired. Both sides keep the other's key |
| Mac | `closed`, `refuse` | Sidelong isn't adding computers now, or the person said no |
| agent | `monitors`, `devices`, `sessions` | What this computer has, each time it changes. Wireless receivers are in a list of their own (`receivers`). Logitech's tell what's on them (`tells`), and those devices are in `list` |
| agent | `key` | A key was pressed on a keyboard in `rules` |
| agent | `stayed` | A device couldn't be sent away |
| Mac | `rules` | This computer's input on each shared monitor, the keyboards whose key presses count, and the receivers that move between the computers |
| Mac | `switch` | Select a monitor's input, with LG's own command if `lg` is set |
| Mac | `send` | Send a Logitech device to another of its computers |
| Mac | `workspace` | Only to another Mac: the computers, and where the workspace is now |
| other Mac | `move` | Someone pressed a computer's button there |
| other Mac | `leave` | It leaves the workspace |

While the Mac is asleep, the agent brings the shared monitors here by itself when a device arrives, or a receiver in `rules`. Once the Mac is back, `devices` also names those that came and left meanwhile (`visited`), because the one that woke the Mac up takes the workspace there.
