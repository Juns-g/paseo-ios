English | [简体中文](README.zh-CN.md)

# Paseo iOS

A native SwiftUI client for iPhone and iPad for the [Paseo](https://github.com/getpaseo/paseo) coding-agent
daemon. It is built for people who find the official Expo / React Native app slow on long conversations: the
transcript is a native UIKit view that only lays out what changes and never re-renders the whole
conversation.

> **Unofficial.** This is an independent project, not affiliated with, sponsored by or endorsed by the Paseo
> project. It talks to a Paseo daemon you run yourself, through Paseo's own client SDK. The app icon is
> currently Paseo's own, used temporarily under Apache-2.0, which grants no trademark rights; see
> [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

> **Language.** The app's interface is in Simplified Chinese only for now.

## Features

- **Several Paseo hosts in one list.** Every enabled host stays connected, and their conversations merge
  into one list with host badges and a host filter. A LAN address and a relay pairing link for the same
  daemon merge into one host with two routes: the app picks the faster one, moves to the relay when you
  leave the local network, and switches back when you return.
- **Native, incremental transcript.** Markdown is parsed with cmark-gfm into rows. Only the changing tail
  of a streaming reply is re-parsed, and rows are measured off the main thread. Finished turns fold into
  one line ("4分12秒 · 编辑 7 个文件"), and a running turn shows a single live progress line.
- **Inline images.** Images in replies (files on the host, read through the daemon's read-only file
  access, or `http(s)` / `data:` URLs) show as thumbnails and open full screen with zoom and sharing.
- **Sub-agents folded under their parent.** Children don't crowd the list. The parent shows how many it
  has and whether any are working or waiting, and you can move between parent and child.
- **Sending while a turn runs:** steer the current turn, interrupt it, or queue messages that go out when
  it ends. Supported hosts synchronize their queue across clients.
- **Approval and question cards** for permissions, plans and multi-question forms.
- **The conversation list:** pinned workspaces, grouping (running / finished, by project, by status), sort,
  filters, search, swipe actions, context menus, and hiding on this device. Conversations can be
  archived, renamed and labelled.
- **New conversations:** pick the host, project, agent profile, provider, model, mode and thinking level.
  The last choice is remembered, and models can be starred. On supported hosts, choose a standalone
  managed workspace, the project directory, an existing workspace, or a new or existing worktree.
- **iPad:** a sidebar plus detail split view, a centred readable column, form sheets and keyboard
  shortcuts. iPhone, Slide Over and narrow windows use the single-column layout.
- **Offline cache:** the list and the last rows of each conversation show at once while the app reconnects.
- **Push and Live Activities** (needs a daemon that accepts native APNs tokens, such as the user's fork, and
  a build with the push entitlement; see "Push" below): every enabled host gets this device's token on each
  connect. Tapping a notification opens its conversation on its host. A conversation you send to gets a
  Live Activity (lock screen and Dynamic Island) showing 运行中 / 等你处理 / 已完成 / 出错了. The app updates it
  while it runs, and the daemon pushes updates through the activity's own token when it doesn't. 设置 › 通知
  shows the permission and each host's registration.
- **Routes and latency:** 设置 › 主机 and 更多 › 主机概况 list each host's routes (局域网, Tailscale, 中继), each with
  its measured latency, and the live route is checked. 使用线路 is 自动 (race them all, LAN first) or one
  fixed route.
- **Chat text:** bold that CommonMark leaves literal next to CJK punctuation (`**重要。**的`) is bold.
  `$…$` and `$$…$$` show their formula source in monospace (no math renderer). Code blocks and formula
  blocks have a copy button.
- **Sending** shows the outgoing message and progress immediately. While waiting for the host to
  confirm, you can start drafting the next message. Failed messages can be retried.
- **Conversation folders** are under 更多 › 会话文件夹 and the project picker. Expand a folder to open
  a conversation or add a member. Enable 显示已归档会话 to include archived conversations.
- **Workspace tools** open from the conversation list under 更多 › 文件和终端. Pick a host and working
  directory there, or open 文件 or 终端 directly from a conversation’s ⋯ menu for its directory.
  更多 › 主机概况 shows the connection and conversation counts. With the host-overview plugin it also
  shows CPU, memory, disk, uptime, agent CLIs and versions.
- **Terminals** (终端) show the workspace's daemon terminals, drawn by SwiftTerm. Attach
  to a running one (its screen is restored), start a new one, end one (with a confirmation). An accessory row
  has Esc, Tab, Ctrl, arrows and `| ~ / -`; a hardware keyboard works on iPad. After a reconnect or a route
  switch the terminal is restored. Leaving the screen leaves it running on the host.
- **Files** (文件) let you browse the workspace's directory, read only. Folders load as they open, with a
  breadcrumb, folders first, sizes and dates. Text and code preview inline (monospaced, the first 1 MB),
  images inline, anything else through Quick Look or the share sheet.

## Status and compatibility

- **Bundled SDK:** `@getpaseo/client` and `@getpaseo/protocol` 0.22.0.
- **Compatibility:** Paseo 0.22.0 contracts verified with isolated fixtures. Device authentication
  uses a local Keychain identity. Standalone workspaces, server queues and read-only provider subagent
  timelines use the host's advertised capabilities.
- **Devices:** iOS / iPadOS 26 or later. Tested on an iPhone 17 Pro (iOS 27) and an iPad Pro 11-inch
  (iPadOS 27.2).
- **Not done yet:**
  - attaching arbitrary files or adding images when starting a conversation;
  - archiving or detaching sub-agents from their parent;
  - removing labels (the daemon has no way to remove one);
  - SSH and Unix-socket host addresses;
  - an English interface.

## Requirements

- macOS with **Xcode 26 or later** (iOS 26 SDK). Tested with Xcode 27.1.
- [xtool](https://github.com/xtool-org/xtool), which turns the Swift package into an Xcode project:
  `brew install --cask xtool`.
- Python 3, for `scripts/add-app-icon.py`.
- Node.js and npm, only if you rebuild the JavaScript bridge. The built bundle is checked in. Tested with
  Node 24.
- An Apple ID to sign the app. A free account works (see below).

## Build

```sh
git clone https://github.com/Juns-g/paseo-ios.git
cd paseo-ios

# Optional: rebuild the JavaScript bridge (Sources/PaseoCore/Resources/paseo-bridge.js).
(cd js && npm ci && npm run build)

# Generate the Xcode project (into xtool/), then add the app icon to it.
xtool dev generate-xcode-project
python3 scripts/add-app-icon.py
```

`scripts/add-app-icon.py` is needed because xtool only copies an icon PNG into the app, which leaves iOS
without a proper app icon. The script adds the asset catalog (`Resources/Assets.xcassets`) to the
generated project so Xcode compiles it. Run it again whenever you regenerate the project; running it twice
is harmless.

Then build and install, either:

- **in Xcode:** open `xtool/PaseoMobile.xcworkspace`, select the `PaseoMobile-App` target, set your team
  under Signing & Capabilities, pick your device and press Run; or
- **from the command line:**

  ```sh
  cd xtool
  xcodebuild -workspace PaseoMobile.xcworkspace -scheme PaseoMobile-App \
    -destination generic/platform=iOS -derivedDataPath ../.build/xcode \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM=<your team id> build
  xcrun devicectl list devices
  xcrun devicectl device install app --device <device id> \
    ../.build/xcode/Build/Products/Debug-iphoneos/PaseoMobile-App.app
  ```

### Tests

```sh
swift build --build-system native --product PaseoMobilePackageTests
swift test --build-system native --skip-build
```

The tests cover PaseoCore (list arrangement, the transcript projection, hosts and routes, sub-agents,
images and so on) and run on macOS. `--build-system native` keeps SwiftPM from also building the iOS-only
SwiftUI target for macOS. Recent toolchains warn that the flag is deprecated; it still works.

### Sideloading with a free Apple ID

- Add your Apple ID in Xcode › Settings › Accounts. Its "Personal Team" can sign the app; its team id is
  shown in the target's Signing & Capabilities.
- Turn on Developer Mode on the device (Settings › Privacy & Security › Developer Mode).
- A free team's provisioning profiles expire after **7 days**. Rebuild and reinstall to renew them; the
  app's data stays.
- A free team also needs a bundle id of your own (next section).

## Push

Push is built but not signed in by default: the App ID `page.juns.paseo` needs the Push Notifications
capability first (developer portal › Identifiers). Live Activities work locally without it.
- **To enable:** add the entitlements file to `xtool.yml` and regenerate:

  ```sh
  printf 'entitlementsPath: Entitlements/PaseoMobile-Push.entitlements\n' >> xtool.yml && xtool dev generate-xcode-project && python3 scripts/add-app-icon.py
  ```

  The file says `aps-environment = development`; an App Store / TestFlight export rewrites it to `production`.
- **Environment:** the app picks the token environment from its own provisioning profile (development → sandbox;
  no embedded profile, as in TestFlight and App Store builds → production).
- **Widget extension:** the Live Activity widget is `page.juns.paseo.PaseoWidgets`. Signing needs that App ID
  too, which automatic signing creates.

## Use your own bundle id

The bundle id is set in one place: `bundleID` in `xtool.yml` (currently `page.juns.paseo`, the
maintainer's). Change it to a reverse-DNS name of your own, then regenerate the project and re-add the
icon:

```sh
xtool dev generate-xcode-project
python3 scripts/add-app-icon.py
```

Everything else follows from it at run time: queue labels, the log subsystem and the Keychain service name
(`AppIdentity` in `Sources/PaseoCore/AppIdentity.swift`). Changing the id installs a separate app; hosts
added in the old one are not carried over.

## Connecting to your daemon

Open the app and add a host, either with a pairing link (through Paseo's relay) or with a direct address.

- **Pairing link (works anywhere, end-to-end encrypted).** The relay is off until you enable it. In Paseo
  Desktop, open Settings › your host › Pair a device and enable the relay. Or run `paseo daemon pair` on
  the computer running the daemon. Copy the pairing link and paste it into the app.
- **Direct address (LAN or Tailscale).** By default the daemon listens on `127.0.0.1:6767`, which the phone
  can't reach. Make it listen on an address the phone can reach (your LAN or Tailscale IP), then restart
  it:

  ```sh
  paseo daemon config set daemon.listen 192.168.1.20:6767
  paseo daemon restart
  ```

  Then enter `192.168.1.20:6767` in the app (a `ws://` or `wss://` URL also works). If the daemon has a
  password, add it as `ws://192.168.1.20:6767?password=…`. The first direct connection asks for Local
  Network access.
- **Both.** Add the address and the pairing link of the same daemon and they become two routes of one
  host. On the local network it uses the direct route; elsewhere, the relay.

See Paseo's [connectivity guide](https://github.com/getpaseo/paseo/blob/main/public-docs/connectivity.md)
for more.

## Architecture

The app does not reimplement Paseo's protocol. Paseo's official client SDK, including its end-to-end
encryption, is bundled with esbuild and runs inside JavaScriptCore, one runtime per host. Swift provides the
host APIs it needs (WebSocket, timers, randomness) and receives shaped, coalesced events over a single
ordered channel. Swift then folds the timeline, projects it into Markdown rows, lays them out on a background
queue and draws them in a recycling UIKit scroll view. The native transcript and much of the conversation
UI are adapted from Monocode's native client. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) has the details,
the debug launch arguments and the read-only probe used to check the app against a real daemon.

## Credits and licence

- [Paseo](https://github.com/getpaseo/paseo) (Apache-2.0): its client SDK is bundled, and the data semantics,
  several behaviours and the current icon come from its official app.
- [Monocode](https://github.com/hardbeat920/monocode) (MIT): the native transcript, list rows, running cues,
  composer and cards are adapted from its native mobile client.
- Swift packages: [swift-cmark](https://github.com/swiftlang/swift-cmark),
  [swift-markdown-ui](https://github.com/gonzalezreal/swift-markdown-ui),
  [NetworkImage](https://github.com/gonzalezreal/NetworkImage) and
  [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (the terminal emulator).

Paseo iOS is licensed under the [Apache License 2.0](LICENSE). Adapted files say where they come from, and
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) has every source and licence text.
