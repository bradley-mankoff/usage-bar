# usage-bar

usage-bar is a macOS menu bar item that shows how much of each AI subscription or credit
balance is used. With no configuration its label is Claude's five-hour then weekly percent, and
its menu holds one card per login that has a credential on this Mac: Claude, OpenCode Go,
Gemini, Muse Code, every ChatGPT (Codex) seat, and every OpenRouter and Token Harbor login. A provider
with several logins gets one card per login, titled with the pi login when more than one shows,
such as `OpenRouter (orfree)`; with one login the title is the plain provider name. It
reads every credential from where pi (by default `~/.pi/agent/auth.json`) and Claude Code
(the login Keychain item `Claude Code-credentials`) already keep it, never refreshes or writes
one, and polls them once a minute by default while the Mac's displays are awake. Token Harbor's key comes from pi's model list, `models.json` beside that auth file,
read the way pi reads it: a value starting with `!` is a command whose output is the key, a
value naming a set environment variable is that variable, and anything else is the key
itself; an `api_key` entry of the same name in pi's auth file wins. Gemini is the exception:
the Gemini provider reads no credential at all, and instead runs Google's own
`agy usage --json` program, which uses agy's own sign-in exactly as it does
when a person runs it by hand; usage-bar never reads the Keychain item or any file agy keeps,
and never calls a Google address itself. The Gemini provider needs agy signed in on this Mac:
without agy, or signed out of it (or signed in with an API key), there is no Gemini card. Muse Code is the
same kind of exception: the Muse Code provider reads no credential at all, and instead runs Meta's own
`muse usage --json` program, looked for at `~/.local/bin/muse` then `/opt/homebrew/bin/muse`, which uses
Muse Code's own sign-in exactly as it does when a person runs it by hand, with `MUSE_NO_AUTO_UPDATE=1`
and `MUSE_LOGIN=0` set for the run so it neither updates nor signs in; usage-bar never reads any file
muse keeps and never calls a Meta address itself. The Muse Code provider needs Muse Code signed in on
this Mac: without muse, or signed out of it, there is no Muse Code card. After
every refresh the running app saves what its menu shows as one Bar Snapshot
to `~/.local/state/bars/usage-bar.json`, so the status page and pi's footer read the same
numbers without asking the providers again: it refreshes every 15 seconds while someone is
looking (the menu is open, or the status page's wanted marker is under a minute old) and
every 60 seconds otherwise, asks the providers no more than once per `refreshSeconds`, and
writes the same results again in between so the file's `generatedAt` stays fresh. While the
Mac's displays are asleep it does not refresh unless its settings file changes, so the file
otherwise keeps the numbers from when they went dark; it refreshes again as soon as they wake. The menu's
label and menu are drawn by bar-kit's shared renderer from that same Snapshot in memory, so
the three bars look alike and the menu, the file and the status page cannot disagree. The
menu's Refresh button asks the providers at once when tapped, even inside `refreshSeconds`;
its "Updated" time is the Snapshot's `generatedAt`, the last refresh, which may rewrite the
same provider results between asks. A provider with no credential, or whose sign-in has
expired, is hidden rather than shown as an error. A config file can order the providers,
hide some, choose the menu bar label, the pi auth file, the refresh interval and extra link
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

To remove it, run `launchctl bootout gui/$(id -u)/com.bradley-mankoff.usagebar`, then delete
`~/Applications/UsageBar.app` and `~/Library/LaunchAgents/com.bradley-mankoff.usagebar.plist`.

## Configuration

usage-bar reads `~/.config/usage-bar/config.json` when it launches and watches it while
running: a saved change is picked up within a few seconds and the providers are polled at
once with the new settings, with no restart. Every key is optional: without a file the bar
shows every login that has a credential, labels itself with Claude, reads pi's auth
file and refreshes every minute while the displays are awake.

The installer also puts `usage-bar-snapshot` and `usage-bar-config` in `~/.local/bin`.

`usage-bar-snapshot` polls the providers once, with the same settings file the app reads, and
prints the result on standard output as one Bar Snapshot: a `bar-snapshot/1` JSON document with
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
| `providers` | `["claude", "opencode-go", "gemini", "muse", "codex", "openrouter", "tokenharbor"]` | The order the provider cards appear in the menu. It sets the order only: a provider it does not name still shows, after the named ones, in the default order (Claude, OpenCode Go, Gemini, Muse Code, Codex, OpenRouter, Token Harbor), so an empty list means no particular order, not no cards. Every shown provider is polled and its credentials read (Gemini and Muse Code read no credential: they run agy and muse, which must be signed in). Codex draws one card per seat, and OpenRouter and Token Harbor one card per login. A provider in `hidden` is left out. |
| `hidden` | `[]` | Providers never polled and never shown, even when `providers` names them; their credentials are never read. It wins over `providers`. |
| `menuBar` | `"claude"` | Which provider's windows the menu bar label shows, using that provider's first two windows: Claude's five-hour then weekly, OpenCode Go's rolling then weekly, Gemini's five-hour then weekly, Muse Code's five-hour then weekly, the first Codex seat's five-hour then weekly, OpenRouter's share of its credits used, or Token Harbor's weekly use. A provider with several logins reads its first showing login in card order. If that provider is hidden or has no login, the label shows `?`. |
| `piAuthFile` | `"~/.pi/agent/auth.json"` | pi's auth file: the OAuth logins and API keys the bar reads for Claude, Codex, OpenCode Go and OpenRouter. Token Harbor's login is found in the model list (`models.json`) beside it. The Claude Code Keychain item is still read when `claude` is polled. |
| `refreshSeconds` | `60` | How often the shown providers are polled, in seconds, from 60 to 3600. A value outside that range is read as the nearer limit. The menu's Refresh button polls at once when tapped, whatever this says. |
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

shows bar-kit's Label and Popup over a fixed Snapshot covering every account card, a Codex
seat's banked resets, the OpenRouter balance and a link card, in a borderless window. Add
`--capture-video <folder>` to capture that window as PNG frames instead; the project's demo
video is made from those frames.

## Acknowledgements

- The `usage` command of [oh-my-pi](https://github.com/can1357/oh-my-pi) by can1357 was this
  bar's first data source and showed which usage endpoints the providers answer.
- [pi](https://github.com/earendil-works/pi) by Mario Zechner and
  [Claude Code](https://github.com/anthropics/claude-code) keep the sign-ins the bar reads.

The usage endpoints the bar calls are the ones the providers' own apps use, not documented
public APIs, so a provider can change them at any time. usage-bar is not affiliated with
Anthropic, OpenAI, OpenCode, OpenRouter, Token Harbor, Google or Meta.

## License

MIT. See [LICENSE](LICENSE).
