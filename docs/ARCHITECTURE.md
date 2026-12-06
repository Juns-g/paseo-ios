# Architecture

How Paseo iOS is built: the JavaScript bridge, the native transcript, the list, hosts and routes, and the
tools used to develop and verify it. For what the app is and how to build it, see the
[README](../README.md).

The conversation screen's native UIKit transcript, list rows, running cues and cards are adapted from
[Monocode](https://github.com/hardbeat920/monocode) (MIT). Data semantics follow the official Paseo app
(Apache-2.0). Every adapted file starts with an `// Adapted from …` comment; licence texts are in
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).

## Overview

The protocol and its encryption are **not rewritten in Swift**. The official `@getpaseo/client` SDK (pinned
at `0.14.0-beta.2`) is bundled by esbuild into one IIFE and runs in JavaScriptCore on a dedicated serial
queue; Swift only provides the host APIs the SDK needs.

```
┌──────────────────────── SwiftUI (main thread) ─────────────────────┐
│ ConversationListView  ConversationView  SettingsView  ConnectView  │
│      ▲ @Observable AppStore (list) / TimelineModel (per conversation)│
└──────┼─────────────────────────────────────────────────────────────┘
       │ shaped, coalesced events (FIFO onto the main thread); calls only acknowledge
┌──────┴─────────── PaseoCore (one JS serial queue per host) ─────────┐
│ PaseoBridge ── __paseo.call(id, method, json) ──▶ js/src/bridge.ts  │
│      ▲            ◀── __native.reply / __native.post ──             │
│ JSRuntime: JSContext + __native (timers, WebSocket, random, UTF-8)  │
│ WebSocketHost: URLSessionWebSocketTask (text + binary frames)       │
└──────┬──────────────────────────────────────────────────────────────┘
       │ ws://host:port/ws (direct) or wss:// relay (end-to-end encrypted by the SDK)
       ▼
   Paseo daemon
```

- **The boundary.** Swift never parses raw protocol frames. `bridge.ts` exposes coarse async calls:
  - **reads:** connect / route attempts, listAgents, listPins, listArchived, openTimeline, loadOlder, ping,
    launchOptions, providers, readImage, fileSize, workspaceChoices, worktreeOptions, checkoutStatus,
    checkoutDiff;
  - **writes:** sendMessage, cancelAgent, respondToPermission, archiveAgent, unarchiveAgent, deleteAgent,
    renameAgent, renameWorkspace, addLabels, setPinned, markRead, markUnread, setMode, setModel,
    setThinking, createConversation (optionally joining a workspace, or on an existing or new worktree;
    the idempotency key comes from the phone, one per send). sendMessage and createConversation carry
    images.

  The bridge shapes list snapshots, pin sets, timeline resets and live deltas into JSON events pushed to
  Swift. State travels only on this one ordered event channel, and replies only say "done", so a later
  delta is never overtaken by an older snapshot.
- **Guard on writes.** Every call that changes the daemon goes through `HostSession.mutatingBridge()`. The
  DEBUG launch argument `-PaseoOpen …` makes the whole session read-only, so automated screenshots can
  never change real agents (not even the read mark sent when a conversation opens). A refused write is
  skipped silently and logged in 设置 › 诊断 as `只读模式：已跳过 <call>`.
- **Streaming merge.** Timelines use the official app's `projected` + `wholeTurns` paging: tail first, then
  `before` cursors going back. Live events are merged in JS by the daemon's projection rules (adjacent
  assistant/reasoning chunks concatenate; a tool call's lifecycle merges). They are flushed to Swift every
  100 ms; directory updates every 250 ms. A seq gap, a new epoch, a replace notice or a reconnect reloads
  the tail.

## Conversation screen

- **Rendering** (from Monocode's native transcript).
  - `TimelineBuffer` gives every row a stable id (its first seq), replaces in place, inserts by seq and
    de-duplicates pages.
  - `TranscriptProjector` (PaseoCore, unit-tested) projects the folded timeline into drawable rows. Each
    reply is split into Markdown top-level blocks (a code block or table becomes one row per line). While
    a reply streams, only the last two blocks are re-parsed, and row ids don't change.
  - `TranscriptLayoutEngine` measures rows on a background serial queue and prepares CoreText layout two
    screens above and below the viewport.
  - `NativeTranscriptView` (a UIScrollView with a reuse pool, hosted in SwiftUI by a
    `UIViewRepresentable`) mounts only visible rows. Newly streamed words fade in.
  - A sent prompt is anchored under the header; following the reply uses a CADisplayLink. Folds animate
    with Core Animation clipping.
  - Scrolling never parses or lays out text.
  - While the user drags or flings, the view follows the reply only near the end, so scrolling up stays
    put while text streams or images load.
- **Folding** (`TimelineGrouping`, the official app's turn-collapse rule).
  - Once a turn ends, the thinking, tool calls and interim messages before the final reply fold into one
    line under the prompt ("4分12秒 · 编辑 7 个文件、运行 22 条命令"). Opening it shows one row per tool;
    opening a tool shows its detail.
  - A running turn folds only its work, with a one-line live progress at the end.
  - Block ids come from their first row, so live deltas, the end of a turn and loading older pages never
    change existing ids. Folding is cached per buffer.
- **Markdown.** The conversation screen parses Markdown into rows with cmark-gfm (swift-cmark 0.9.0,
  `TranscriptMarkdown`). The earlier SwiftUI renderer
  ([MarkdownUI](https://github.com/gonzalezreal/swift-markdown-ui) 2.4.1 + `PaseoMarkdownTheme`, Swift 5
  mode) is kept in DEBUG builds only, as a benchmark baseline (`-PaseoTranscript legacy`).
- **Running cues.** One shared 80 ms clock drives every braille spinner (⠋⠙⠹…), which stops when off
  screen. A running turn is a single "spinner + shimmering text + timer" line. When it ends, the same line
  becomes "Opus 5.5 · 用时 1分33秒", and under the reply are copy, turn details and the finish time. While
  an approval or a question waits, the line says so.
- **Images** (`ImageSource` / `TranscriptImage`, unit-tested; the official app's Markdown images).
  - An image in a reply is its own row: a thumbnail fitted to the readable column, aspect kept, rounded,
    at most 360 pt tall.
  - While it loads, the row is a fixed-height placeholder with a spinner. The row's height changes once,
    when the size is known.
  - On failure it reads "图片无法加载 · <file>" (with the size when the file is too large); tapping retries.
  - Tapping an image opens it full screen, Photos-style: it fits below the top bar, pinch or double-tap
    zooms, a single tap hides the bars, and the share sheet saves or copies the file.
  - `file://`, `~`, absolute and relative paths (relative to the agent's directory) are read from that
    agent's host through the daemon's read-only file read (the SDK's `readFile`, capped at 20 MB).
    `http(s)` and `data:` sources are used directly.
  - Thumbnails, sizes and recent bytes are cached in memory by host + path, with limits.
  - An image is read only when its row comes on screen.
  - User messages carry only text in the daemon's timeline, so there are no attached user images to show.
- **Approval and question cards** (`PromptTracker`, unit-tested; per-appearance tokens from Monocode).
  - Answering hides only that card, and the next one shows at once.
  - A request id that comes back with different content gets a fresh card.
- **Sending while a turn runs** (`FollowUpQueue` / `SendBehavior`, unit-tested; the official app's
  `sendBehavior` and queue).
  - 设置 › 行为 › 运行中发送 chooses between steering the current turn (default), interrupting and sending,
    or queueing. A long press on send uses the other one.
  - Queued messages live in this device's memory and show above the composer. When the turn ends they are
    sent in order as steers; the message id is the daemon's message id, so a retry never duplicates.
  - Each queued message can be steered now, taken back into the composer, or removed.
  - Stopping a turn or a failed send pauses the queue until 继续 / 重试.
  - Nothing is queued while an approval or question is pending (it would be stuck behind it).
  - A successful steer briefly shows "已引导到当前回合".

## List

- **Arrangement** (`ListArrangement`, pure functions with unit tests; rows adapted from Monocode's
  SessionCard).
  - The compact mode is one line: the provider mark (a spinner while running), title and age.
  - The expanded mode is two lines: title + time, then branch · project + model + mark. A custom layout
    (`RowMetaLayout`, with `RowMetaWidths` unit-tested) shares the second line's width: the branch keeps
    its first eight characters before the model name shortens, and the project is cut first.
  - Sections: pinned (the daemon's workspace pins), then running / finished (default), or by project, by
    status, or none.
  - Sort: recent activity, created, name or status.
  - Filters: all, running, needs input, unread, archived.
  - Search covers title, project, workspace, branch and labels.
  - Hidden conversations and projects, and collapsed sections, are stored on this device only.
- **Project scope** (`ProjectScope`, unit-tested; Monocode's phone drawer and desktop project rail).
  - The list shows everything (全部) or one project, identified as project sections are (host +
    `projectKey`, `scopedProjectKey`). Inside a scope, pinned / live / grouping / sort / filters work as
    usual; search stays global so any conversation can be found.
  - Projects are ordered pinned first (one of their workspaces is pinned), then by latest activity, and
    respect hidden projects and the host filter. Their count is the rows that project's scope shows.
  - A glass chip strip under the title switches in one tap; the leading folder button (or the title
    menu's 切换项目…) opens a drawer sheet with counts, running / needs-input / unread cues and search.
    ⌘⌥← / ⌘⌥→ step to the previous / next project and stop at either end.
  - 新建对话 (button, ⌘N, empty state) preselects the scope's host and project.
  - The scope is stored per device (`pref.listProject`) and used again while that project is listed,
    else the list shows everything. The iPad sidebar is the same list, so it shares the scope.
- **Sub-agents** (`SubAgentFamily`, unit-tested; parent from the `paseo.parent-agent-id` label, as the
  official app; a parent on another daemon doesn't count).
  - While its parent is in the list, a child has no row of its own. The parent's row shows "↳ 13", or
    "↳ 2 运行中" / "↳ 1 待处理" when children are working or waiting.
  - Search and filters show matching children as their own rows, with "↳ <parent title>".
  - A child whose parent isn't listed (archived, not loaded, hidden or filtered out) stays a normal row.
  - In a parent conversation, a "子任务 N" pill above the composer lists its children. A child shows
    "来自：<parent title>" under its header, which goes back to the parent.
- **Labels.** As in the official sidebar, list rows don't show agents' `key=value` labels (often other
  agents' bookkeeping). Labels stay searchable and are listed in 添加标签.

## Hosts

- **Several hosts at once** (one `HostSession` per host; `AppStore` merges and routes).
  - Every enabled host has its own JavaScriptCore runtime and SDK client, connected at the same time and
    independently, so a slow relay never holds up a LAN host.
  - Conversations merge into one list. With more than one host, rows carry a host badge, and the list can
    be filtered by host.
  - Opening, sending, approving and every other action are routed by `AgentRef(host, agent)` to the
    conversation's own host. A new conversation picks its host first, then that host's project and
    provider.
  - Agent ids, project paths and workspace ids are unique only within one daemon, so the list prefixes
    them with the host (`HostScope`).
  - 设置 › 主机 enables or disables each host.
- **One host, several routes** (`HostRoute` / `RouteRace` / `HostMerge`, unit-tested; the official app's
  `HostProfile.connections`).
  - A host is identified by its daemon's `serverId`. An address or pairing link that reaches a daemon
    already added becomes another route of that host instead of a second host.
  - All routes connect side by side, and the first to connect wins. A LAN route that also connects within
    300 ms is preferred.
  - When the connection drops and isn't back within 3 s, or the device leaves the local network
    (`NWPathMonitor`), the app moves to another route.
  - On return to the foreground or to the local network, it tries LAN again and switches back, keeping
    the open conversation.
  - 设置 › 主机 › a host lists its routes (the current one and its latency), and can add, remove and test
    routes.
- **Credentials.** Host metadata is in UserDefaults. Each route's address (pairing links are secrets and
  may carry a password) lives only in the Keychain, with the route's id as the account.
- **Cache.** Application Support (`Paseo/v2/<host>`) keeps each host's conversation list and the last 80
  rows of each conversation. Launch shows the cache, then refreshes. The format version is bumped when
  the model changes.

## Other behaviour

- **New conversation defaults** (`LaunchPreferences`, unit-tested; the official app's `FormPreferences`).
  The app remembers the provider last used, and per provider its model, mode and per-model thinking
  level, falling back to the provider's defaults when the host doesn't offer them. The model menu can
  star models; starred ones come first (on this device, for every host).
- **Titles and read state.**
  - A workspace rename (here, elsewhere, or generated by the daemon) updates the list and the header
    live. A sub-agent shows and renames its own title.
  - Opening a finished or failed conversation shows it as read at once. The daemon's attention clear is
    sent separately: one at a time per conversation, waited on for at most 5 s.
- **iPad.**
  - At regular width (full screen in either orientation, or a wide window), the app uses a
    `NavigationSplitView`: the conversation list as a collapsible sidebar (about 320 pt, selection
    highlighted) and the selected conversation as the detail. In portrait the sidebar overlays, as the
    system does by default.
  - At compact width (iPhone, Slide Over, a narrow Split View or Stage Manager window) it is the
    single-column stack. Both layouts share `Router.path`, so resizing keeps the open conversation.
  - The conversation, its cards and the composer sit in a centred readable column of at most 760 pt
    (`ReadableColumn`, unit-tested). The floating sidebar is a leading safe-area inset, and the column is
    centred beside it, on the composer's centre line. The transcript lays rows out at the column's width
    and offset; its background and scroll indicator stay full width.
  - New conversation, settings, rename, labels and turn details open as form or page sheets.
  - Keyboard: ⌘N new conversation (in the list's project scope), ⌘F search, ⌘↩ send, ⌘. stop the
    running turn, ⌘⌥← / ⌘⌥→ previous / next project, ⌘, settings.

## The app icon

The icon is `Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png` (one 1024 px universal image).
xtool's `iconPath` only copies a PNG into the app (a legacy `CFBundleIconFile` and no `Assets.car`), so
`scripts/add-app-icon.py` adds the asset catalog to the Xcode project xtool generates: a Resources build
phase and `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon`. Xcode then compiles `Assets.car` and writes
`CFBundleIcons` / `CFBundleIconName`. The script is idempotent; run it after every
`xtool dev generate-xcode-project`. For now the icon is Paseo's own, used temporarily; see
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).

## JavaScriptCore host APIs (`js/src/polyfills.ts`)

| API | Why | How |
| --- | --- | --- |
| `WebSocket` | The SDK transport uses `globalThis.WebSocket` | Swift `URLSessionWebSocketTask`; an empty subprotocol list must not be sent, or the handshake is refused |
| `setTimeout` / `setInterval` / `clear*` | Reconnects, timeouts, coalescing timers | Callbacks stay in JS; Swift only schedules ids on the JS queue |
| `crypto.getRandomValues` / `randomUUID` | tweetnacl, the relay handshake, message ids | `SecRandomCopyBytes` written straight into the typed array |
| `self` | tweetnacl detects a browser through `self.crypto` | `self = globalThis` |
| `TextEncoder` / `TextDecoder` | Binary frames and relay encryption | Swift UTF-8 encoding and decoding (zero-copy ArrayBuffer) |
| `URL` / `URLSearchParams` | `parseHostTarget`, endpoint building | A small absolute-URL implementation |
| `AbortController` / `AbortSignal`, `EventTarget` / `Event` | SDK options and subscriptions | Minimal implementations |
| `atob` / `btoa`, `performance.now`, `queueMicrotask`, `console` | Miscellaneous | Pure JS, or forwarded to the Swift log |
| `__native.base64` | Image bytes on their way to Swift | One native copy instead of a per-character JS loop |

The SDK's 10 MB zod-aot validator is replaced by **the same official runtime Zod schema**
(`js/src/ws-outbound-validation.ts`). Validation is not relaxed, and the bundle shrinks from 5.1 MB to
about 870 KB.

## Directory map

```
Package.swift            SwiftPM: PaseoCore (platform-neutral), PaseoMobile (SwiftUI; packed as the app by xtool),
                         PaseoMarkdownTheme (DEBUG baseline), paseo-probe (macOS verification tool)
xtool.yml, Info.plist    bundle id (xtool.yml); local-network usage text; ATS allows LAN ws://
js/                      bridge.ts + polyfills.ts → esbuild → Sources/PaseoCore/Resources/paseo-bridge.js
Resources/               Assets.xcassets with the app icon
scripts/add-app-icon.py  adds the asset catalog to the generated Xcode project
Sources/PaseoCore        JSRuntime, WebSocketHost, PaseoBridge, models, AppStore, HostSession, HostStore,
                         host routes, TimelineBuffer / TimelineGrouping, TranscriptMarkdown / TranscriptProjection,
                         ListArrangement, sub-agents, follow-up queue, images, DiskCache
Sources/PaseoMobile      views: list, conversation, native transcript (Transcript*.swift, NativeTranscriptView),
                         composer and cards, new conversation, settings, host details, image viewer
Sources/PaseoMarkdownTheme  MarkdownUI theme (Swift 5 mode; DEBUG baseline only)
Sources/paseo-probe      read-only checks against a real daemon (prints counts and timings only)
Tests/PaseoCoreTests     unit tests for PaseoCore
THIRD_PARTY_NOTICES.md   adapted sources and licence texts
```

## Development

Build and test commands are in the [README](../README.md#build). A few more:

```sh
# macOS: PaseoCore + the probe
swift build --build-system native --product paseo-probe
# iOS compile check without signing (after generating the Xcode project)
cd xtool && xcodebuild -workspace PaseoMobile.xcworkspace -scheme PaseoMobile-App \
  -destination generic/platform=iOS CODE_SIGNING_ALLOWED=NO build
```

`--build-system native` builds only what the product needs. With the default build system, SwiftPM also
builds the SwiftUI target for macOS, which fails (it uses iOS-only APIs). Recent toolchains warn that the
flag is deprecated; it still works.

### DEBUG launch arguments

Any `-PaseoOpen …` makes the session **read-only** (see "Guard on writes").

| Argument | Effect |
| --- | --- |
| `-PaseoOpen list\|settings\|new\|agent:<id>\|agent:<host>:<id>` | Opens that screen. `agent:<id>` uses the host that has the agent (waiting up to 20 s for hosts to connect); `agent:<host>:<id>` names the host by name or list badge |
| `-PaseoHost <host:port>` | On an install with no hosts, adds a direct host (with `-PaseoOpen`) |
| `-PaseoScroll <fraction>` | With `agent:…`: once the live rows arrive, jumps to that fraction (0 = top of what is loaded, 1 = end) and stays |
| `-PaseoExpandWork YES` | Work blocks start open |
| `-pref.theme light\|dark` | Theme for this launch |
| `-PaseoShowSkeleton YES` | Shows the loading skeleton |
| `-PaseoQueueSample YES` | With `agent:…`: two local sample messages in a paused queue (nothing is sent) |
| `-PaseoChildren YES` | With `agent:<parent>`: opens the sub-agent sheet |
| `-PaseoColumnGuides YES` | Draws the readable column's edges over the transcript |
| `-PaseoSimulateSend YES` | Appends a local, unsent prompt to check the anchor after sending |
| `-PaseoBench YES [-PaseoTranscript legacy]` | Times the first screen, scripted fast scrolling and a local simulated stream; writes `Documents/bench-<renderer>.json` |
| `-PaseoMore\|-PaseoLabel\|-PaseoRename first\|<id>` | With `-PaseoOpen list`: opens that row's 更多 dialog, label sheet or rename sheet |

### Read-only probe

`paseo-probe` connects, lists agents, reads a timeline (tail plus one older page), subscribes and
disconnects. A pairing link is passed only through an environment variable and is never printed.

```sh
P=$(swift build --build-system native --show-bin-path)/paseo-probe
$P --direct 127.0.0.1:6767 [--watch <seconds>]
PASEO_PAIRING="$(paseo daemon pair --json | python3 -c 'import json,sys;print(json.load(sys.stdin)["connectionUri"])')" \
  $P --pairing-env PASEO_PAIRING
```

| Flag | Checks |
| --- | --- |
| `--longest <N>` | Pages each of the N most recent conversations back to its start (at most 15 pages each), folding after every page; prints open and fold times and whether old item ids are kept |
| `--transcript <id>` | Native transcript projection for one conversation: cold and warm, everything expanded, and incremental versus full parsing of its longest reply streamed 12 characters at a time |
| `--race-file <file>` | Races the `--direct` address (as LAN) against the pairing link in the file (as relay), as host routes do, then lists agents on the winner |
| `--projects` | The list's project switcher: projects in order with their row, running, waiting and unread counts, and the rows each project's scope shows |
| `--images <title>` | For the conversation whose title contains `<title>`: its Markdown images through the app's own pipeline (resolve, read, decode), plus the too-large path |

## Status

| Area | State |
| --- | --- |
| JS bundle (esbuild IIFE, about 870 KB) | ✅ |
| PaseoCore unit tests (macOS) | ✅ 146 tests |
| iOS build and install | ✅ tested on an iPhone 17 Pro (iOS 27) and an iPad Pro 11-inch (M5, iPadOS 27.2) |
| List: pins, grouping / sort / filters / search, swipe actions, context menus, hiding, archived, sub-agent folding | ✅ |
| Conversation: native transcript, folded work, live progress, Markdown, inline images, composer, mode / model / thinking, approval / question / error / usage-limit cards, turn details, steer / interrupt / queue | ✅ |
| New conversation: host, project, agent profiles, provider / model / mode / thinking, first message | ✅ |
| Hosts: several at once, LAN + relay routes per host, failover and switch-back | ✅ |
| iPad: split view, readable column, sheets, keyboard shortcuts | ✅ |
| Push notifications, sending images or files, worktree isolation and start branch, terminals, file browser, archiving or detaching sub-agents from the parent | ✗ not yet |
