# usage-bar

usage-bar is a macOS menu bar item that shows how much of each AI subscription or credit
balance is used. With no configuration its label is Claude's five-hour then weekly percent, and
its menu holds one card per login pi-chains' usage reader reports: Claude, OpenCode Go,
Gemini, Muse Code, every ChatGPT (Codex) seat, and every OpenRouter and Token Harbor login. A provider
with several logins gets one card per login, titled with the pi login when more than one shows,
such as `OpenRouter (orfree)`; with one login the title is the plain provider name. A login
of a provider usage-bar does not know gets no card, and the other cards go on showing. It
asks no provider for usage and reads no sign-in itself. Instead it runs pi-chains' usage reader,
`pi-chains-usage.mjs --json`. The reader is found in `git/github.com/bradley-mankoff/pi-chains/bin/`
inside the folder holding the configured sign-in file, by default `~/.pi/agent`, and that folder
is passed to the reader as `--agent-dir`. It draws the numbers in the reader's answer, and asks
the reader once a minute by default while the Mac's displays are awake. After every refresh the
running app saves what its menu shows as one Bar Snapshot
to `~/.local/state/bars/usage-bar.json`, so the status page and pi's footer read the same
numbers without asking pi-chains again: it refreshes every 15 seconds while someone is
looking (the menu is open, or the status page's wanted marker is under a minute old) and
every 60 seconds otherwise, asks the reader no more than once per `refreshSeconds`, and
writes the same results again in between so the file's `generatedAt` stays fresh. While the
Mac's displays are asleep it does not refresh unless its settings file changes, so the file
otherwise keeps the numbers from when they went dark; it refreshes again as soon as they wake. The menu's
label and menu are drawn by bar-kit's shared renderer from that same Snapshot in memory, so
the three bars look alike and the menu, the file and the status page cannot disagree. The
menu's Refresh button asks the reader at once when tapped, even inside `refreshSeconds`,
passing `--refresh`; its "Updated" time is the Snapshot's `generatedAt`, the last refresh,
which may rewrite the same reader results between asks. A card whose newest number is
older than the refresh interval plus two minutes says how old it is after its subtitle,
such as `Max · 8m old`, and the age goes away at the next good check. A login the reader
calls signed out keeps its card with its last numbers and their age for as long as at
least one of its windows still has a reset time ahead; once all have passed, or where no
window has a reset time, it has no card. One whose check failed but which has kept numbers
shows them, and one whose check failed with no numbers shows a red notice with the
reader's reason. A Muse Code login
with no window and a good check has no card. When the reader cannot be asked at all, one red
notice first in the menu says which reason stopped it, never anything the
reader itself printed: that pi-chains is missing, with the command that installs it
(`pi install git:github.com/bradley-mankoff/pi-chains`); that Node is missing; that pi-chains
needs updating, with the command that updates it
(`pi update git:github.com/bradley-mankoff/pi-chains`); that pi-chains took too long to
answer; that its answer could not be read; or,
when the reader ran but failed, that usage-bar could not get its numbers from pi-chains.
Cards already shown stay below the notice. A config file can order the
providers, hide some, choose the menu bar label, the pi auth file, the refresh interval and extra link
cards; see [Configuration](#configuration).

## Install

```sh
./install.sh
```

That builds the app with `swift build -c release`, installs it as
`~/Applications/UsageBar.app`, signs it ad hoc, and loads the login job
`com.bradley-mankoff.usagebar` from `~/Library/LaunchAgents`, which opens it at login and
restarts it after a crash. It also copies the two command-line programs, `usage-bar-snapshot`
and `usage-bar-config`, into `~/.local/bin`. It needs macOS 13 or later and a Swift toolchain
(`xcode-select --install`).

It also needs pi-chains and Node: pi-chains is installed with
`pi install git:github.com/bradley-mankoff/pi-chains`, and Node is looked for at
`/opt/homebrew/bin/node`, `/usr/local/bin/node` and `~/.local/bin/node`.

To remove it, run `launchctl bootout gui/$(id -u)/com.bradley-mankoff.usagebar`, then delete
`~/Applications/UsageBar.app` and `~/Library/LaunchAgents/com.bradley-mankoff.usagebar.plist`.

## Configuration

usage-bar reads `~/.config/usage-bar/config.json` when it launches and watches it while
running: a saved change is picked up within a few seconds and the reader is asked at
once with the new settings, with no restart. Every key is optional: without a file the bar
shows every login the reader reports for a provider it knows, labels itself with
Claude, finds the reader in the folder holding `piAuthFile` (by default `~/.pi/agent`)
and refreshes every minute while the displays are awake.

The installer also puts `usage-bar-snapshot` and `usage-bar-config` in `~/.local/bin`.

`usage-bar-snapshot` asks pi-chains' usage reader once, with the same settings file the app
reads, and prints the result on standard output as one Bar Snapshot: a `bar-snapshot/1` JSON document with
the Label and every section the menu shows. It prints nothing secret, and it writes nothing: the
Snapshot file at `~/.local/state/bars/usage-bar.json` is written only by the running app. An
optional argument names a different settings file.

`usage-bar-config get` prints
the settings the status page's settings window offers — the provider order, the hidden
providers, the label's provider, the refresh interval and the link cards, in bar-kit's
`bar-config/1` format, with their allowed choices and limits — and `usage-bar-config set`
reads any subset of new values on standard input, checks them, saves them to the config
file atomically and prints the new document; a bad value is refused with one plain
sentence naming the field and nothing is changed. The pi auth file path is never offered
and is kept as it is.

| Key | Default | Meaning |
| --- | --- | --- |
| `providers` | `["claude", "opencode-go", "gemini", "muse", "codex", "openrouter", "tokenharbor"]` | The order the provider cards appear in the menu. It sets the order only: a provider it does not name still shows, after the named ones, in the default order (Claude, OpenCode Go, Gemini, Muse Code, Codex, OpenRouter, Token Harbor), so an empty list means no particular order, not no cards. Cards are drawn from the reader's answer in this order. Codex draws one card per seat, and OpenRouter and Token Harbor one card per login. A provider in `hidden` is left out. |
| `hidden` | `[]` | Providers never shown, even when `providers` names them; each one is passed to the reader as `--except`, so the reader leaves it out of its check as well. It wins over `providers`. |
| `menuBar` | `"claude"` | Which provider's windows the menu bar label shows, using that provider's first two windows: Claude's five-hour then weekly, OpenCode Go's rolling then weekly, Gemini's five-hour then weekly, Muse Code's five-hour then weekly, the first Codex seat's five-hour then weekly, OpenRouter's share of its credits used, or Token Harbor's weekly use. A provider with several logins reads its first showing login in card order. If that provider is hidden or has no login, the label shows `?`. |
| `piAuthFile` | `"~/.pi/agent/auth.json"` | pi's auth file. The bar reads no sign-in from it: the folder holding it (by default `~/.pi/agent`) is where pi-chains' usage reader is found, in `git/github.com/bradley-mankoff/pi-chains/bin/pi-chains-usage.mjs`, and that folder is passed to the reader as `--agent-dir`. |
| `refreshSeconds` | `60` | How often the bar asks pi-chains' usage reader, in seconds, from 60 to 3600. A value outside that range is read as the nearer limit. The menu's Refresh button asks the reader at once when tapped, whatever this says. |
| `links` | `[]` | Extra link cards after the provider cards. Each entry has a `title` and a `url`, and the menu shows it as a link that opens the URL in the default browser. |

A config that pins every key and adds a link card:

```json
{
  "providers": ["claude", "opencode-go", "gemini", "muse", "codex", "openrouter", "tokenharbor"],
  "hidden": [],
  "menuBar": "claude",
  "piAuthFile": "~/.pi/agent/auth.json",
  "refreshSeconds": 60,
  "links": [
    {"title": "OpenAI usage", "url": "https://platform.openai.com/usage"}
  ]
}
```

## Tests

```sh
swift test
```

## Demo

```sh
swift run UsageBarDemo
```

shows bar-kit's Label and Popup over two fixed Snapshots from a fixed reader answer covering
every account card, a Codex seat's banked resets, the OpenRouter balance and a link card, in a
borderless window — every number current first, then the same menu with Claude at
"Max · 8m old". Add
`--capture-video <folder>` to capture that window as PNG frames instead; the project's demo
video is made from those frames.

## Acknowledgements

- The `usage` command of [oh-my-pi](https://github.com/can1357/oh-my-pi) by can1357 was this
  bar's first data source and showed which usage endpoints the providers answer.
- [pi-chains](https://github.com/bradley-mankoff/pi-chains) asks the providers for usage
  and reads the sign-ins; usage-bar draws what its usage reader reports.

usage-bar calls no provider itself, so a change in pi-chains or at a provider can change its
numbers at any time. usage-bar is not affiliated with Anthropic, OpenAI, OpenCode, OpenRouter,
Token Harbor, Google or Meta.

## License

MIT. See [LICENSE](LICENSE).
