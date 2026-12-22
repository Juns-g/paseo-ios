# Architecture

How Paseo iOS is built: the JavaScript bridge, the native transcript, the list, hosts and routes, and the
tools used to develop and verify it. For what the app is and how to build it, see the
[README](../README.md).

The conversation screen's native UIKit transcript, list rows, running cues and cards are adapted from
[Monocode](https://github.com/hardbeat920/monocode) (MIT). Data semantics follow the official Paseo app
(Apache-2.0). Every adapted file starts with an `// Adapted from …` comment; licence texts are in
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).

## Overview

The official `@getpaseo/client` SDK (pinned
at `0.22.0`) is bundled by esbuild into one IIFE and runs in JavaScriptCore on a dedicated serial
queue. Swift provides the host APIs, including CryptoKit signing with a device-only Keychain identity.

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
    checkoutDiff, listTerminals, attachTerminal / detachTerminal, listDirectory, readFile, downloadToken,
    hostOverview;
  - **writes:** sendMessage, cancelAgent, respondToPermission, archiveAgent, unarchiveAgent, deleteAgent,
    renameAgent, renameWorkspace, addLabels, setPinned, markRead, markUnread, setMode, setModel,
    setThinking, createConversation (optionally joining a workspace, or on an existing or new worktree;
    the idempotency key comes from the phone, one per send), createTerminal, killTerminal, register /
    unregisterPushToken (the SDK's fire-and-forget `register_push_token`), and terminal
    keystrokes. sendMessage and createConversation carry images.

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

## Terminals and files

The app's root is a system `TabView` (`.sidebarAdaptable`, so iPad gets a tab bar or sidebar on its own):
对话 (the list and conversation screens, unchanged, including the iPad split view), 文件, 终端 and 更多.
The last three show one host (`Router.toolsHostID`, else the default host), switched under the title.
文件 and 终端 work in one `WorkspacePlace` (`Router.toolsPlace`, else the host's most recent;
`WorkspacePlace.recent` lists the directories of the host's live conversations, one per directory, newest first, each carrying its newest conversation's workspace for new terminals; unit-tested). A
conversation's ⋯ › 文件 / 终端 sets both and switches tab (`Router.openTool`), the same views. 更多 shows
the connection and conversation counts, plus the `host-overview` plugin's machine stats when the daemon
has it (`invokePluginRpc("host-overview", "host.overview", {})`, the SDK's existing plugin RPC, polled
every 5 s while shown; daemons without it show the basics only), and settings.
The terminal screen and a conversation on the phone hide the tab bar.

- **Terminal stream, off the event channel.** Output never goes through `__native.post` (JSON, ordered
  with the timeline). The bridge's terminal observer hands each frame's bytes to `__native.term(id, kind,
  bytes)`: one native copy, no JSON or base64. `TerminalStreamBatcher` (unit-tested) collects chunks on the
  JS queue and hops to the main thread once per burst, merging adjacent output; a restore drops what was
  still pending for that terminal. Keystrokes and resizes go the other way as direct calls
  (`__paseo.terminalInput` / `terminalResize`) with no reply, queued in order on the JS queue.
- **Attach, as the official app** (`terminal-stream-controller.ts`): claim the size (`resize` with intent
  `claim` when the daemon has `terminal-size-ownership`), then subscribe with a `visible-snapshot` restore
  of 500 scrollback lines (`terminal-restore-modes`; older daemons send a cell grid, drawn as plain text).
  Each restore resets SwiftTerm (RIS) and feeds the screen. A terminal on screen is attached again, with a
  restore, after the host reconnects and after a route switch (a new SDK client). Leaving the screen
  releases the subscription; the terminal keeps running. Ending one asks first.
- **Workspace-owned terminals.** Newer daemons require a `workspaceId` to create a terminal (they fall back
  to looking one up from the `cwd`); the conversation's workspace is sent.
- **Keys.** SwiftTerm handles the software and hardware keyboards (iPad). The accessory row (`TerminalKey`,
  unit-tested) sends Esc, Tab, arrows and `| ~ / -`; Ctrl is a latch on SwiftTerm's `controlModifier`, so it
  applies to the next typed key. SwiftTerm doesn't expose DECCKM, so `CursorKeyModeTracker` (unit-tested)
  follows `CSI ? 1 h/l` and RIS in the output, across chunks, for the row's arrow keys.
- **Files** (`FilePath`, `Breadcrumb`, `FileEntry.sorted`, `ByteCount`, `FilePreviewKind`, unit-tested).
  Listing is the daemon's read-only file explorer, one folder at a time, cached while the browser is open;
  paths are relative to the workspace directory. Text and code (by name) read up to 1 MB and show in a
  monospaced, selectable text view; a larger text file (up to 8 MB) shows its first 1 MB. Images decode up
  to 20 MB. Anything else, and 分享 for any file, makes a local copy: over HTTP from the daemon's
  self-authenticating `/api/files/download?token=…` on a direct route, otherwise (relay, or HTTP refused)
  through the socket's `readFile`, up to 32 MB. The copy opens in Quick Look or the share sheet and is
  deleted when the preview closes. Nothing is written, renamed, deleted or uploaded.
- **Read-only sessions** (`-PaseoOpen`): creating or ending a terminal and keystrokes are refused like any
  other write; attaching, listing and reading files still work.

## Push, Live Activities and routes

- **Push** (`PushCenter`; token formats and environment detection in `PaseoCore/Push.swift`, unit-tested).
  - After permission, APNs gives a device token. It is registered as `apns:<sandbox|production>:<hex>` with
    every enabled host on every connect (the daemon leases tokens; a register renews the lease) and again
    when it changes.
  - The environment comes from the app's embedded provisioning profile (`aps-environment`). TestFlight and App
    Store builds have none, so their tokens are production.
  - A tapped notification opens `agentId` on the host whose daemon has its `serverId` (the fork's payload keys,
    at the top level beside `aps`).
  - The push entitlement is a separate file, not in the build by default (README "Push").
- **Live Activities** (`LiveActivityCenter`, the `PaseoLiveActivity` target, and the `PaseoWidgets` widget
  extension packed by xtool's `extensions`).
  - A prompt sent from the phone (or a new conversation) starts an activity for that conversation.
  - `AgentActivityState(agent:)` (unit-tested) follows the list: waiting on a pending request, running, error,
    else done. The running clock starts at the last prompt.
  - Final states end the activity, which stays on the lock screen for 15 minutes.
  - Each activity's push token goes to its host as `apns-la:<env>:<activityId>:<hex>`, removed when it ends. The
    daemon's `liveactivity` pushes carry the same `content-state` JSON (`{status, agentTitle, hostName, detail?,
    updatedAt}`; `updatedAt` in seconds, milliseconds or ISO 8601).
  - Taps open `paseo://agent/<hostID>/<agentId>`.
- **Routes** (`RouteLabel`, `RoutePlan.candidates`, unit-tested). Direct routes on 100.64.0.0/10,
  `fd7a:115c:a1e0::/48` or `*.ts.net` are labelled Tailscale.
  - A pinned route (`HostConfig.pinnedRouteID`) is the only one connected. It never upgrades or fails over; the
    SDK keeps retrying it.
  - 自动 keeps the race (LAN preferred).
  - `HostRoutesSection` (设置 › 主机, 更多) probes the other routes once per visit for their connect time; the
    live route shows its ping.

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
- **CJK and math** (`InlineRepair`, unit-tested).
  - Literal `**` pairs that cmark's flanking rules leave next to CJK text or punctuation become bold.
  - `$…$` (pandoc's rule, so currency stays text) shows as monospaced source.
  - A paragraph that is a `$$…$$` block becomes a monospaced block.
  - Code and formula blocks carry their whole text on the first row, for a copy button at the block's top right.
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
  - On hosts with `agentMessageQueue`, the SDK syncs the authoritative queue. The host acknowledges
    acceptance or queueing. Its acknowledgement does not report whether a provider steered or started a turn.
  - The queue supports promotion, withdrawal and editing of user messages with their source attachments.
    Older hosts keep the local queue. Previously queued local messages need manual review after a host upgrades.
  - The host may hold its queue after a stop. Sending a queued message now uses the host's promote operation.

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
- **Folders.** A session's assignment is the `monocodeFolder` key in its daemon agent metadata.
  Host ID, daemon project ID (or the host's projectless scope) and folder ID identify a folder.
  Presentation comes from the greatest folder Unix-ms timestamp, then the greatest agent update
  timestamp, then the lexicographically greatest agent ID (UTF-8 order). Hidden and pinned
  members contribute to this choice. Workspace rows fold within the same assignment, and pinned
  sessions keep their place above folders. Collapse state stays in the device's per-host lists.
  An edit reads all scope pages, including archived sessions visible to the host connection, then
  patches each member individually. The result names failed sessions and refreshes from the daemon.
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
| `__native.term` | Terminal output and restores on their way to Swift | Bytes copied once into `Data`, batched to the main thread per burst (not an SDK need; the bridge's own channel) |

The bundle uses the release's runtime Zod schema and unknown-variant handling
(`js/src/ws-outbound-validation.ts`). The build adds the reference revision's provider inheritance
field to the schema. The DeviceAuth handshake runs inside the SDK transport with a native Ed25519 signer.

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
                         ListArrangement, sub-agents, follow-up queue, images, DiskCache, terminals
                         (TerminalConnection, stream batching, keys) and file-browser paths
Sources/PaseoMobile      views: list, conversation, native transcript (Transcript*.swift, NativeTranscriptView),
                         composer and cards, new conversation, settings, host details, image viewer,
                         tabs and the host overview (ToolTabs), terminals (TerminalViews, SwiftTerm), file browser
Sources/PaseoLiveActivity  the Live Activity's attributes and state (shared by the app and the widget)
Sources/PaseoWidgets     the widget extension (Live Activities), packed by xtool.yml `extensions`
Extensions/, Entitlements/  the widget's Info.plist; the push entitlements (not in the build by default)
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
| `--files <dir>` | The file browser's reads in `<dir>`: listing, one sub-folder, one text file, a download token and (direct routes) the HTTP download compared with the socket read. Read-only |
| `--terminal-roundtrip <dir> [--workspace <id>]` | **Writes one terminal:** lists terminals, creates one in `<dir>` (newer daemons need the workspace it belongs to), echoes a marker, reads it back, re-attaches (the restore must hold the marker), then kills that terminal. Touches no other terminal |

## Status

The device checks below are from earlier app versions. The 0.22.0 bridge has isolated fixture coverage.

| Area | State |
| --- | --- |
| JS bundle (esbuild IIFE, about 1 MiB) | ✅ |
| PaseoCore tests (macOS) | ✅ unit and JavaScriptCore fixture tests |
| iOS build and install | ✅ tested on an iPhone 17 Pro (iOS 27) and an iPad Pro 11-inch (M5, iPadOS 27.2) |
| List: pins, grouping / sort / filters / search, swipe actions, context menus, hiding, archived, sub-agent folding | ✅ |
| Conversation: native transcript, folded work, live progress, Markdown, inline images, composer, mode / model / thinking, approval / question / error / usage-limit cards, turn details, steer / interrupt / queue | ✅ |
| New conversation: host, project, agent profiles, provider / model / mode / thinking, first message | ✅ |
| Hosts: several at once, LAN + relay routes per host, failover and switch-back | ✅ |
| iPad: split view, readable column, sheets, keyboard shortcuts | ✅ |
| Terminals and read-only file browser | ✅ tried on an iPhone 17 Pro (terminal, Ctrl under Pinyin, files) |
| Tabs (对话 / 文件 / 终端 / 更多), host and workspace switchers, host overview | 🟡 iOS build only, not yet tried on a device |
| Push, Live Activities, route pinning, CJK bold / math fallback / code copy | 🟡 iOS build only; push needs the App ID capability |
| Sending arbitrary files, archiving or detaching sub-agents from the parent | ✗ not yet |
