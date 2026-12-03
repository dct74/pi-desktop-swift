# Pi Desk

A native macOS front-end for the [Pi coding agent](https://github.com/earendil-works/pi) CLI,
written in SwiftUI. It speaks the `pi --mode rpc` protocol directly — no Node, no WebView,
no Tauri.

> Status: **M5**. Launching starts a fresh session; the sidebar is there when you
> want an old one. Session browser, transcript with markdown/code highlighting, folded tool
> workflows, model + thinking pickers, queueing (steer/follow-up), compaction, fork/clone,
> session tree, docked command terminal, settings, update checks, extension dialogs
> (select/confirm/input/editor), file preview and finish notifications. Still missing:
> packages pane and pi theme packs.

## Why

The Tauri shell ([dct74/pi-desktop](https://github.com/dct74/pi-desktop), now archived) works, but every
session open pays for a WebView: ~170 MB resident, 16.6 MB bundle, 200–300 ms first paint.
This project keeps the same runtime model (the real `pi` CLI does all the agent work) and
drops the web layer:

| | Tauri shell | Pi Desk |
|---|---|---|
| Bundle | 16.6 MB | 0.66 MB |
| Memory (`phys_footprint`) | 52 MB app + 17 GPU + 92 WebContent + 7 Networking ≈ **168 MB** | **96 MB** (single process) |
| Session open | ~0.45 s | dominated by `pi` startup (~0.4 s) |

Sessions, extensions, skills, credentials and settings stay in `~/.pi/agent`, shared with
the terminal CLI — the app never owns that state.

## Build

Requires the Swift toolchain (Command Line Tools are enough, full Xcode is not) and `pi` on
`PATH`:

```bash
npm install -g @earendil-works/pi-coding-agent
```

```bash
swift build -c release      # or: swift build
swift test                  # 44 tests
./scripts/build-app.sh      # wraps the binary into build/Pi Desk.app
open "build/Pi Desk.app"
```

Homebrew (macOS, Apple Silicon):

```bash
brew tap dct74/pi-desktop
brew trust dct74/pi-desktop
brew install --cask pi-desk
```

or `./scripts/build-dmg.sh` to produce the release dmg yourself.

### Headless self test

The whole pipeline can run without a UI — useful in CI or after a pi upgrade:

```bash
.build/debug/PiDesk --selftest          # discovery → spawn → state → scan → open → messages
.build/debug/PiDesk --selftest --selftest-send   # …and send a prompt
```

## Layout

```
Sources/PiDeskCore            # no UI imports, unit tested
  PiDiscovery.swift           # env overrides → PATH → Homebrew/npm prefixes
  RpcClient.swift             # `pi --mode rpc` process, JSONL framing, request/response
  PiSessionController.swift   # command wrappers + event stream → PiSessionEvent
  DeltaCoalescer.swift        # batches streamed text before it reaches the UI
  SessionStore.swift          # ~/.pi/agent/sessions scan, header parse, (path,size,mtime) cache
  ScrollSettle.swift          # pure geometry: is the transcript settled at its end?
  SlashCommands.swift         # `/command` matching for the composer palette
  DeepSeekMetering.swift      # CNY pricing, peak hours, account balance
  Models.swift, Timeline.swift, Markdown.swift, ProtocolModels.swift, ExtensionUI.swift …
Sources/PiDesk                # SwiftUI app + headless self test
  AppStore.swift              # state + lifecycle; the rest are `AppStore+*.swift` by topic
  ContentView.swift           # NavigationSplitView; SessionSidebar/ChatPane/Composer/Dialogs
  PiDeskMain.swift            # window, menu bar, quit path, palette keys
  TranscriptProbe.swift       # reads the transcript's scroll position (never moves it)
  ThemedScrollArea.swift      # scroller styling
Tests/PiDeskTests             # swift-testing suites (118)
scripts/build-app.sh          # binary → .app bundle + ad-hoc codesign
```

## Protocol notes

- stdin/stdout are newline-delimited JSON; commands carry an `id` that the response repeats.
- 33 RPC commands exist in pi 1.7. M1 uses `get_state`, `get_messages`, `switch_session`,
  `new_session`, `prompt`, `abort` and answers `extension_ui_request` records (notify is
  shown as status, everything else is declined so extensions never hang).
- `get_messages` returns the whole transcript; Pi Desk renders the last 200 rows for now.

## Packages

⇧⌘P (or the toolbar box icon) opens a package panel backed by
`~/.pi/agent/settings.json`: it lists installed sources with their kind (npm /
git / local), installs a new source through `pi install`, removes with
`pi remove`, and updates everything with `pi update`. Command output is shown in
the panel so failures are visible.

## Extension widgets

`setWidget` text blocks are pinned above or below the composer, keyed per
extension (a later request with the same key replaces it, no lines clears it).
Blocks are capped at 40 stored lines and show 6 with a "show more" toggle, so a
chatty extension cannot push the composer off screen. Used by extensions such as
`pi-subagents` for run/fleet status.

## Attachments

Files can be dragged onto the chat or picked with the paperclip button. Images
(png/jpeg/webp/gif, up to 10 MB) are sent as base64 `ImageContent` in `prompt`;
everything else is queued as an `@path` reference that pi reads with its own
tools. Queued items show as chips above the composer and can be removed before
sending.

## Usage bar

A slim line under the composer carries the same figures as the TUI footer, from
`get_session_stats`: `↑input ↓output · CH hit-rate · context%/window (auto)`. The
context figure turns amber above 70% and red above 90%. On the right: session spend
and the DeepSeek account balance.

Spend is computed in yuan with DeepSeek's official price table (peak hours are
Beijing Mon–Fri 09:00–12:00 and 14:00–18:00, off-peak is half price), the same way
the `pi-open-tui` extension does it, so the number matches the TUI. For other models
pi's own `cost` estimate is shown in dollars. The balance comes from
`GET /user/balance` with the key from `DEEPSEEK_API_KEY` or `auth.json`, cached for a
minute and refreshed on the same rhythm as the extension; without a key the figure
is simply absent.

## Slash commands

Typing `/` at the start of the composer opens a palette: app actions (`/model`,
`/thinking`, `/compact`, `/fork`, `/clone`, `/tree`, `/new`, `/copy`, `/settings`,
`/packages`, `/quit`), plus everything pi reports through `get_commands` — extension
commands, prompt templates and skills. `↑`/`↓` move, `⏎` runs or completes, `esc`
dismisses. Remote commands are completed as `/name ` so you can add arguments; pi
expands them when the message is sent, exactly as in the TUI.

## Sidebar

Session rows have a right-click menu: open, rename (stored as a `session_info`
entry), fork from a message, copy the session path or id, reveal in Finder, open
the project folder, reload the list, and delete the session file (with a
confirmation).

Scroll views use a themed scroller: the track is painted in the container's own
background colour (so the strip blends in), the knob contrasts, and the scroller
only appears while you are scrolling and fades out 0.9s after the last event.

## Fonts

Settings → Interface font / Conversation font let you pick a family (any installed
family, or System) and a size. One size setting scales every hard-coded size in
the app, so the chrome and the transcript stay proportional; conversation sizing
also covers Markdown, code blocks and the AppKit-rendered paragraph views.

## Background behaviour

Locking the screen or turning the display off does not suspend the app — macOS keeps it
running — and Pi Desk holds a `beginActivity` for its lifetime so App Nap does not
coalesce timers or throttle I/O while nobody is watching. While a pi turn is in progress
it additionally holds `.userInitiated`, which keeps the machine from idle-sleeping until
the turn ends. When the display wakes, the screen is unlocked or the app becomes active
again, the transcript, state and usage figures are re-read.

Closing the window still quits the app (and stops pi) — there is no dockless background
mode.

## Profiling launch and quit

Every launch and quit appends milestones to `~/Library/Logs/PiDesk/perf.log`, one
`<epoch seconds> +<ms since launch> <label>` per line (the file is reset past 256 KB):

| Label | Meaning |
|---|---|
| `launch ppid=<pid>(<name>) tty=<yes\|no>` | where the app came from — launchd + no tty means Finder |
| `window shown`, `sessions from snapshot`, `sessions scan done` | startup phases |
| `main.blocked <ms>` | the main queue took longer than 200 ms to answer a probe, i.e. a key press would look ignored |
| `activity.base`, `activity.run started/ended` | the background activities held |
| `cmd-q received` → `quit.*` | the fast quit path, step by step |
| `appkit.shouldTerminate` / `appkit.willTerminate` | a quit that came from AppKit instead (logout, `osascript quit`) |
| `watcher.gone` | written by a helper process once this one really disappeared |

Set `PI_DESK_DEBUG=1` as well to also get the RPC traffic log on stderr.

## Shortcuts

| | |
|---|---|
| ⌘, | Settings |
| ⌘J | Toggle the command terminal |
| ⌘N | New session |
| ⌘R | Reload the session list |
| `/` | Slash command palette (in the composer) |

## Scheduled tasks

Tasks queued by the `offpeak` skill (`~/.pi/offpeak/queue/<id>/`) appear in a `Scheduled`
section at the top of the sidebar: state badge, title, relative time. Opening one continues
the worker's own session when it has one, otherwise it shows the task's `journal.md`; a
finished task leaves the section once opened.

A task that records which session asked for it (`origin`, written by the skill from pi's
`PI_SESSION_FILE`) is executed *inside* that session at the next off-peak window — the
runner resumes it with `pi -p --session <origin>` — so the reply lands after the message
that queued it instead of in a separate session. Pi Desk does not have to be running for
that; it only has to not be holding the session: while a session is open the app writes
`~/.pi/agent/session-status/<session-id>.lease`, and the runner skips any session whose
lease is fresh (or whose file was written to in the last ten minutes) and tries again in
the next window.

## Known issues

- Switching sessions paints one frame of the new transcript at the previous session's scroll
  offset before the pin lands. Roughly five approaches were tried (synchronous pin, one
  confirmation instead of three, `.defaultScrollAnchor`, a shorter settle, moving the clip
  view); none removed the frame. An `NSTableView` transcript (v0.9.0) was reverted for
  measurement loops in automatic row heights.

## Roadmap

- pi theme packs (not needed so far)

## License

MIT.
