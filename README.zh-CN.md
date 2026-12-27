[English](README.md) | 简体中文

# Paseo iOS

[Paseo](https://github.com/getpaseo/paseo) 编程智能体守护进程的原生客户端，用 SwiftUI 写成，支持 iPhone 和 iPad。
官方的 Expo / React Native 应用在长对话里容易卡顿，这个项目就是为此而做：会话记录是原生 UIKit 视图，
只排版变化的部分，不会把整段对话重新渲染一遍。

> **非官方项目。** 本项目独立开发，与 Paseo 项目没有隶属、赞助或背书关系。它通过 Paseo 自己的客户端 SDK
> 连接你自己运行的守护进程。应用图标目前暂用 Paseo 的官方图标，依据 Apache-2.0 使用，该许可不授予任何商标权；
> 详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

> **界面语言：** 目前只有简体中文。

## 功能

- **多台主机，一个列表。** 启用的主机同时保持连接，会话合并显示，带主机标记，也可以按主机筛选。
  同一台守护进程的局域网地址和中继配对链接会合并成一台主机的两条线路：自动用更快的那条，
  离开局域网时切到中继，回来后再切回局域网。
- **原生、增量的会话记录。** 用 cmark-gfm 把 Markdown 解析成行；流式回复只重新解析变化的末尾，
  行高在后台线程测量。结束的回合折叠成一行（"4分12秒 · 编辑 7 个文件"），进行中的回合只占一行实时进度。
- **图片直接显示。** 回复里的图片（主机上的文件，经守护进程的只读文件读取获取；或 `http(s)`、`data:` 链接）
  显示为缩略图，点开可全屏缩放、分享。
- **子任务收在上级下面。** 子智能体不再挤满列表；上级那一行显示有几个子任务、是否有在运行或等待处理的，
  上下级之间可以直接跳转。
- **回合进行中也能发消息：** 引导当前回合、中断后发送，或者排队到回合结束再发。支持的主机会在不同客户端之间同步队列。
- **批准与提问卡片：** 权限申请、计划确认、多题表单。
- **会话列表：** 置顶的工作区，分组（进行中 / 已完成、按项目、按状态），排序、筛选、搜索，左右滑操作，
  长按菜单，仅在本机隐藏；会话可以归档、重命名、加标签。
- **按项目分开看：** 标题下方的项目条（全部 + 各项目，按最近活动排列，置顶的项目在前）轻点一下就切到
  那个项目，列表只剩它的会话；左上角的文件夹按钮（或点标题 › 切换项目…）打开项目抽屉，能看到每个项目的会话数、
  运行中 / 待处理 / 未读。在项目里新建对话会预选这个项目；搜索仍然搜全部项目。选择会记在本机，下次打开还在
  （项目没了就回到「全部」）。iPad 键盘：⌘⌥← / ⌘⌥→ 切换上一个 / 下一个项目。
- **新建对话：** 选择主机、项目、智能体配置、提供方、模型、模式和思考档位；会记住上次的选择，常用模型可以收藏。
  守护进程支持时，还可以选择从哪里开始：当前目录、新建 worktree（可填分支名和基线分支，发送时才创建）、
  已有 worktree、加入同一项目的已有工作区，或选择无项目的独立工作区。重复点击或重试同一次发送不会建出第二个工作区。
- **查看改动（只读）：** 会话的「更多」菜单里有「改动」：文件列表和增删行数，可切换未提交 / 相对基线，
  点开看统一格式的 diff。不能提交或做其他 Git 操作。
- **发送图片：** 输入框的「+」里可以从相册选图（最多 10 张），发送前会缩小并转成 JPEG。
- **回到上次的会话：** 冷启动时重新打开上次看的会话（会话还在且没有归档时）。
- **iPad：** 侧边栏 + 详情的分栏布局，居中的阅读栏，表单式弹窗，键盘快捷键。iPhone、侧拉和窄窗口仍是单栏。
- **离线缓存：** 重新连接时，列表和每个会话最近的内容先从缓存显示。
- **推送与灵动岛**（需要守护进程支持原生 APNs 令牌，并且构建带推送权限，见下文“推送”）：每次连接都会把本机令牌登记到每台启用的主机；
  点通知打开对应主机上的会话。你发过消息的会话会出现在锁屏和灵动岛上（运行中／等你处理／已完成／出错了），
  App 在前台时本地更新，在后台时由守护进程推送更新。设置 › 通知 显示权限和每台主机的登记情况。
- **线路与延迟：** 设置 › 主机 和 更多 › 主机概况 列出每台主机的线路（局域网、Tailscale、中继）和实测延迟，当前线路打勾；
  “使用线路”可选自动或固定一条。
- **聊天排版：** 中文标点旁的粗体（`**重要。**的`）能正确加粗；`$…$`、`$$…$$` 以等宽原文显示（没有公式渲染）；
  代码块和公式块右上角可复制。
- **发送进度**会在点击发送后立即显示。等待主机确认时可以继续起草下一条，发送失败后可以重试。
- **会话文件夹**可从会话列表的「更多」菜单或项目选择器打开。展开后可以打开或添加会话。开启「显示已归档会话」也能看到已归档的成员。
- **工作区工具**收在会话列表的「更多 › 文件和终端」，可切换主机和工作目录。会话内点「⋯」选择「文件」或「终端」可直接打开当前目录。
  「更多 › 主机概况」显示连接和会话数，守护进程带 `host-overview` 插件时还显示 CPU、内存、磁盘、运行时间、智能体 CLI 和版本。
- **终端**显示工作区在守护进程上的终端，由 SwiftTerm 绘制。可以接入正在运行的终端（恢复屏幕内容）、
  新建、结束（需确认）。键盘上方一行按键：Esc、Tab、Ctrl、方向键和 `| ~ / -`；iPad 可用实体键盘。断线重连或切换线路后
  自动恢复；离开页面后终端仍在主机上运行。
- **文件**支持只读浏览工作区目录。文件夹打开时才加载，有路径导航、文件夹在前、大小和修改时间。文本和代码
  直接预览（等宽，最多前 1 MB），图片直接显示，其他文件用快速查看或分享。

## 状态与兼容性

- **内置 SDK：** `@getpaseo/client` 和 `@getpaseo/protocol` 0.22.0。
- **兼容性：** 使用隔离测试数据核验 Paseo 0.22.0 契约。设备认证使用本机钥匙串中的身份。
  独立工作区、服务端队列和提供方子任务的只读记录，按所连接主机声明的能力启用。
- **设备：** iOS / iPadOS 26 及以上。在 iPhone 17 Pro（iOS 27）和 iPad Pro 11 英寸（iPadOS 27.2）上测试过。
- **还没做的：**
  - 发送文件，以及新建对话时附带图片；
  - 提交、暂存等 Git 操作（改动视图只读）；
  - 在上级会话里归档或解除子任务；
  - 删除标签（守护进程不支持删除）；
  - SSH 和 Unix socket 形式的主机地址；
  - 英文界面。

## 环境要求

- macOS，装有 **Xcode 26 或更新版本**（iOS 26 SDK）。测试用的是 Xcode 27.1。
- [xtool](https://github.com/xtool-org/xtool)，用来把 Swift 包生成 Xcode 工程：`brew install --cask xtool`。
- Python 3，运行 `scripts/add-app-icon.py` 时需要。
- Node.js 和 npm，只有重新构建 JavaScript 桥接层时才需要（构建好的文件已提交到仓库）。测试用的是 Node 24。
- 一个 Apple ID 用于签名，免费账号也可以（见下文）。

## 构建

```sh
git clone https://github.com/Juns-g/paseo-ios.git
cd paseo-ios

# 可选：重新构建 JavaScript 桥接层（Sources/PaseoCore/Resources/paseo-bridge.js）
(cd js && npm ci && npm run build)

# 生成 Xcode 工程（在 xtool/ 下），再把应用图标加进去
xtool dev generate-xcode-project
python3 scripts/add-app-icon.py
```

之所以需要 `scripts/add-app-icon.py`：xtool 只会把图标 PNG 原样拷进应用，iOS 因此认不出正式的应用图标。
这个脚本把资源目录（`Resources/Assets.xcassets`）加进生成的工程，让 Xcode 去编译它。
每次重新生成工程后都要再运行一次；重复运行没有副作用。

然后构建并安装，两种方式任选：

- **用 Xcode：** 打开 `xtool/PaseoMobile.xcworkspace`，选中 `PaseoMobile-App` 目标，在 Signing & Capabilities
  里选好你的团队，选择设备后点运行。
- **用命令行：**

  ```sh
  cd xtool
  xcodebuild -workspace PaseoMobile.xcworkspace -scheme PaseoMobile-App \
    -destination generic/platform=iOS -derivedDataPath ../.build/xcode \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM=<你的团队 ID> build
  xcrun devicectl list devices
  xcrun devicectl device install app --device <设备 ID> \
    ../.build/xcode/Build/Products/Debug-iphoneos/PaseoMobile-App.app
  ```

### 测试

```sh
swift build --build-system native --product PaseoMobilePackageTests
swift test --build-system native --skip-build
```

测试覆盖 PaseoCore（列表排列、会话记录投影、主机与线路、子任务、图片等），在 macOS 上运行。
加 `--build-system native` 是为了不让 SwiftPM 顺带在 macOS 上编译只能用于 iOS 的 SwiftUI 目标。
较新的工具链会提示这个参数已弃用，但目前仍然可用。

### 用免费 Apple ID 侧载

- 在 Xcode › 设置 › 帐户 里添加你的 Apple ID，它自带的 "Personal Team" 就能签名；团队 ID 可以在目标的
  Signing & Capabilities 里看到。
- 在设备上打开开发者模式（设置 › 隐私与安全性 › 开发者模式）。
- 免费团队的描述文件 **7 天** 后过期，重新构建安装一次即可续期，应用里的数据不会丢。
- 免费团队还需要使用你自己的 Bundle ID（见下一节）。

## 推送

推送已经实现，但默认不带推送权限签名：要先在开发者后台给 App ID `page.juns.paseo` 打开 Push Notifications。
不开也能用灵动岛（只在 App 运行时更新）。

- **启用：** 在 `xtool.yml` 里加上权限文件，再重新生成工程：

  ```sh
  printf 'entitlementsPath: Entitlements/PaseoMobile-Push.entitlements\n' >> xtool.yml && xtool dev generate-xcode-project && python3 scripts/add-app-icon.py
  ```

- **推送环境：** App 按自己的描述文件判断开发或正式环境，不需要手改。
- **小组件扩展：** 灵动岛小组件的 Bundle ID 是 `page.juns.paseo.PaseoWidgets`。

## 改成你自己的 Bundle ID

Bundle ID 只在一个地方设置：`xtool.yml` 里的 `bundleID`（现在是维护者自己的 `page.juns.paseo`）。
改成你自己的反向域名，然后重新生成工程、重新加图标：

```sh
xtool dev generate-xcode-project
python3 scripts/add-app-icon.py
```

其余用到它的地方都在运行时自动跟随：队列名、日志子系统、钥匙串服务名（见
`Sources/PaseoCore/AppIdentity.swift` 里的 `AppIdentity`）。改了 ID 会装成另一个应用，旧应用里添加的主机不会带过去。

## 连接你的守护进程

打开应用添加主机，可以用配对链接（经 Paseo 中继），也可以直接填地址。

- **配对链接（在哪都能连，端到端加密）。** 中继默认关闭，需要先打开：在 Paseo 桌面端进入 设置 › 你的主机 ›
  Pair a device，开启中继；或者在运行守护进程的电脑上执行 `paseo daemon pair`。复制配对链接，粘贴到应用里。
- **直连地址（局域网或 Tailscale）。** 守护进程默认只监听 `127.0.0.1:6767`，手机连不上。
  把它改成手机能访问的地址（局域网 IP 或 Tailscale IP），再重启：

  ```sh
  paseo daemon config set daemon.listen 192.168.1.20:6767
  paseo daemon restart
  ```

  然后在应用里填 `192.168.1.20:6767`（也可以填 `ws://` 或 `wss://` 开头的地址）。守护进程设了密码的话，
  写成 `ws://192.168.1.20:6767?password=…`。第一次直连时系统会请求本地网络权限。
- **两个都加。** 同一台守护进程的地址和配对链接会成为同一台主机的两条线路：在局域网里走直连，出门走中继。

更多说明见 Paseo 的[连接指南](https://github.com/getpaseo/paseo/blob/main/public-docs/connectivity.zh-CN.md)。

## 架构

应用没有重写 Paseo 的协议。Paseo 官方客户端 SDK（包括端到端加密）用 esbuild 打包后，跑在 JavaScriptCore 里，
每台主机一个运行时。Swift 提供它需要的宿主能力（WebSocket、定时器、随机数），并通过一条有序通道接收整理、合并好的事件；
之后由 Swift 折叠时间线、投影成 Markdown 行、在后台队列排版，再交给可复用行的 UIKit 滚动视图绘制。
原生会话记录和大部分会话界面移植自 Monocode 的原生客户端。细节、调试启动参数，以及对真实守护进程做只读检查的探针，
见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)（英文）。

## 致谢与许可证

- [Paseo](https://github.com/getpaseo/paseo)（Apache-2.0）：打包了它的客户端 SDK；数据语义、多项行为和目前的图标都来自它的官方应用。
- [Monocode](https://github.com/hardbeat920/monocode)（MIT）：原生会话记录、列表行、运行提示、输入栏和卡片移植自它的原生移动端。
- Swift 依赖：[swift-cmark](https://github.com/swiftlang/swift-cmark)、
  [swift-markdown-ui](https://github.com/gonzalezreal/swift-markdown-ui)、
  [NetworkImage](https://github.com/gonzalezreal/NetworkImage)、
  [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)（终端模拟器）。

Paseo iOS 以 [Apache License 2.0](LICENSE) 授权。移植来的文件开头都注明了出处，所有来源和许可证全文见
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
