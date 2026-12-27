// Live read-path check of the JSC bridge against a real daemon.
// Prints counts and timings only — never titles, content or connection secrets.
//
//   P=$(swift build --build-system native --show-bin-path)/paseo-probe
//   $P --direct 127.0.0.1:6767
//   PASEO_PAIRING=… $P --pairing-env PASEO_PAIRING
//   $P --direct 127.0.0.1:6767 --longest 10   (open-time and paging check, read-only)
//   $P --direct 127.0.0.1:6767 --transcript <agent id>   (native transcript cost, read-only)
//   $P --direct 127.0.0.1:6767 --race-file <pairing-link file>   (route race, read-only)
//   $P --pairing-env PASEO_PAIRING --images <title>   (Markdown images of one conversation, read-only)
//   $P --direct 127.0.0.1:6767 --workspaces [project]   (workspace choices, worktrees, branches, diff counts; read-only)
//   $P --direct 127.0.0.1:6767 --projects   (the project switcher's order and per-project counts; read-only)
//   $P --direct 127.0.0.1:6767 --files <dir>   (the file browser's listing, a text read and a download link; read-only)
//   $P --direct 127.0.0.1:6767 --terminal-roundtrip <dir>   (lists terminals, then creates ONE terminal in <dir>,
//        echoes a marker through it, reads it back and kills that terminal; touches no other terminal;
//        newer daemons also need --workspace <id>, the workspace the terminal belongs to)
#if os(macOS)
import Foundation
import ImageIO
import PaseoCore

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Int] = [:]
    func add(_ key: String, _ n: Int = 1) { lock.withLock { values[key, default: 0] += n } }
    subscript(key: String) -> Int { lock.withLock { values[key, default: 0] } }
}

func histogram<S: Sequence>(_ items: S) -> String where S.Element == String {
    Dictionary(grouping: items, by: { $0 }).map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: " ")
}

func ms(since start: ContinuousClock.Instant) -> Int {
    let elapsed = ContinuousClock.now - start
    return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
}

let arguments = CommandLine.arguments
func value(after flag: String) -> String? {
    arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
}

let target: String
let label: String
if let direct = value(after: "--direct") {
    target = direct
    label = "direct"
} else if let name = value(after: "--pairing-env"), let secret = ProcessInfo.processInfo.environment[name], !secret.isEmpty {
    target = secret
    label = "relay"
} else {
    print("usage: paseo-probe --direct host:port | --pairing-env VAR [--watch seconds]")
    exit(2)
}
let watchSeconds = Int(value(after: "--watch") ?? "10") ?? 10
let longestSweep = value(after: "--longest").flatMap(Int.init)
let transcriptAgent = value(after: "--transcript")

func elapsedMs(_ body: () -> Void) -> Double {
    let start = ContinuousClock.now
    body()
    let elapsed = ContinuousClock.now - start
    return Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000
}

func fmt(_ value: Double) -> String { String(format: "%.2f", value) }

/// Folding the way the conversation screen does, timed.
func grouped(_ rows: [TimelineRow]) -> (items: [TimelineItem], ms: Double) {
    let start = ContinuousClock.now
    let items = TimelineGrouping.items(rows, isLatestTurnOpen: false)
    let elapsed = ContinuousClock.now - start
    return (items, Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
}

let counter = Counter()
let watchedAgent = LockedBox<String?>(nil)
/// Agents that started running during the watch; the probe follows up to two of them.
let newlyRunning = LockedBox<[String]>([])
/// Snapshots arrive as reset events, ordered before any later batch.
let agentList = LockedBox<[AgentSummary]>([])
let firstListAt = LockedBox<ContinuousClock.Instant?>(nil)
let tailRows = LockedBox<[TimelineRow]>([])
/// Terminal output as the app receives it (main thread, batched), by terminal id.
let terminalBytes = LockedBox<[String: Data]>([:])
let terminalChunks = LockedBox<[String]>([])
let bridge = PaseoBridge(
    onEvent: { event in
        switch event {
        case .connection(let status, _, _):
            counter.add("connection.\(status)")
        case .agents(true, let upserts, _):
            agentList.value = upserts
            if firstListAt.value == nil { firstListAt.value = .now }
        case .agents(false, let upserts, _) where watchedAgent.value == nil:
            // Directory pages while listing; the complete list follows as the reset.
            agentList.value += upserts
            if firstListAt.value == nil { firstListAt.value = .now }
        case .agents(false, let upserts, let removals):
            counter.add("agentBatches")
            counter.add("agentUpserts", upserts.count)
            counter.add("agentRemovals", removals.count)
            for agent in upserts where agent.bucket == .running && agent.id != watchedAgent.value {
                newlyRunning.value.append(agent.id)
            }
        case .timeline(let agentId, _, let reset, let rows, _):
            guard agentId == watchedAgent.value else { return }
            if reset {
                tailRows.value = rows
                counter.add("timelineResets")
            } else {
                counter.add("timelineBatches")
                counter.add("timelineRows", rows.count)
            }
        case .pins:
            counter.add("pinBatches")
        case .timelineError:
            counter.add("timelineErrors")
        case .serverInfo, .agentDetail, .archivePreview, .providerChildren, .providerChildChanged, .serverQueue:
            break
        case .workspaceName:
            counter.add("workspaceNames")
        }
    },
    onLog: { level, message in
        // SDK warnings carry no content; keep them visible for debugging.
        if level == "error" || level == "warn" { FileHandle.standardError.write(Data("[js \(level)] \(message)\n".utf8)) }
    },
    onTerminal: { id, chunks in
        for chunk in chunks {
            switch chunk {
            case .output(let data):
                terminalChunks.value.append("output(\(data.count))")
                terminalBytes.value[id, default: Data()] += data
            case .restore(let data):
                terminalChunks.value.append("restore(\(data.count))")
                terminalBytes.value[id] = data
            case .exit(let reason):
                terminalChunks.value.append("exit(\(reason ?? "normal"))")
            }
        }
    }
)

/// `--files <dir>`: the file browser's reads. Prints counts and names of the top level only.
func probeFiles(_ cwd: String) async throws {
    let started = ContinuousClock.now
    let listing = try await bridge.listDirectory(cwd: cwd, path: FilePath.root)
    let sorted = FileEntry.sorted(listing.entries)
    print("[files] listed \(cwd) in \(ms(since: started)) ms: path=\(listing.path) entries=\(sorted.count) dirs=\(sorted.filter(\.isDirectory).count)")
    for entry in sorted.prefix(8) {
        print("  \(entry.isDirectory ? "d" : "-") \(entry.name) path=\(entry.path) size=\(entry.size.map(ByteCount.format) ?? "-") mtime=\(entry.modified.map { "\($0)" } ?? "-")")
    }
    if let folder = sorted.first(where: \.isDirectory) {
        let sub = try await bridge.listDirectory(cwd: cwd, path: folder.path)
        print("[files] \(folder.path): entries=\(sub.entries.count) first=\(sub.entries.first?.path ?? "-")")
    }
    if let text = sorted.first(where: { !$0.isDirectory && FilePreviewKind.classify($0.name) == .text && ($0.size ?? 0) < FilePreviewKind.textLimit }) {
        let file = try await bridge.readFile(cwd: cwd, path: text.path, maxBytes: FilePreviewKind.textLimit)
        print("[files] read \(text.name): kind=\(file.kind) mime=\(file.mime) bytes=\(file.data.count) utf8=\(String(data: file.data, encoding: .utf8) != nil)")
        let link = try await bridge.downloadToken(cwd: cwd, path: text.path)
        print("[files] download token: fileName=\(link.fileName ?? "-") size=\(link.size.map(String.init) ?? "-") url=\(link.url == nil ? "none (relay)" : "direct http")")
        if let url = link.url.flatMap(URL.init(string:)) {
            let (data, response) = try await URLSession.shared.data(from: url)
            print("[files] http download: status=\((response as? HTTPURLResponse)?.statusCode ?? -1) bytes=\(data.count) same=\(data == file.data)")
        }
    }
}

/// `--terminal-roundtrip <dir>`: one terminal, created here and killed here.
func terminalRoundTrip(_ cwd: String) async throws {
    // Daemons since terminals became workspace-owned need a workspace; `--workspace <id>` names one
    // (the terminal still starts in <dir>).
    let workspace = value(after: "--workspace")
    let before = try await bridge.listTerminals(cwd: cwd, workspaceId: workspace)
    print("[terminal] terminals in \(cwd) (workspace \(workspace ?? "-")) before: \(before.count)")
    let terminal = try await bridge.createTerminal(cwd: cwd, workspaceId: workspace, rows: 24, cols: 80)
    print("[terminal] created id=\(terminal.id) name=\(terminal.name)")
    do {
        let attachStart = ContinuousClock.now
        try await bridge.attachTerminal(terminal.id, rows: 24, cols: 80)
        print("[terminal] attached in \(ms(since: attachStart)) ms")
        try await Task.sleep(for: .milliseconds(800))
        bridge.terminalResize(terminal.id, rows: 30, cols: 100)
        let sent = ContinuousClock.now
        bridge.terminalInput(terminal.id, "echo paseo-i1-ok\r")
        var echoed = false
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            let text = String(decoding: terminalBytes.value[terminal.id] ?? Data(), as: UTF8.self)
            // The marker shows twice: the typed command and its output line.
            if text.components(separatedBy: "paseo-i1-ok").count >= 3 { echoed = true; break }
        }
        print("[terminal] marker read back: \(echoed ? "yes" : "no") after \(ms(since: sent)) ms; chunks: \(terminalChunks.value.prefix(12).joined(separator: " "))\(terminalChunks.value.count > 12 ? " …(\(terminalChunks.value.count))" : "")")
        let lines = String(decoding: terminalBytes.value[terminal.id] ?? Data(), as: UTF8.self)
            .components(separatedBy: "\n").filter { $0.contains("paseo-i1-ok") }
        for line in lines { print("  | \(line.replacingOccurrences(of: "\u{1B}", with: "␛").trimmingCharacters(in: .whitespacesAndNewlines).suffix(80))") }
        // Re-attach as a reconnect does: the screen must come back as a restore.
        terminalChunks.value = []
        try await bridge.attachTerminal(terminal.id, rows: 30, cols: 100)
        try await Task.sleep(for: .milliseconds(600))
        let restored = String(decoding: terminalBytes.value[terminal.id] ?? Data(), as: UTF8.self).contains("paseo-i1-ok")
        print("[terminal] re-attach: chunks \(terminalChunks.value.prefix(4).joined(separator: " ")); restore holds marker: \(restored ? "yes" : "no")")
    } catch {
        print("[terminal] error: \(error.localizedDescription)")
    }
    try await bridge.killTerminal(terminal.id)
    try await Task.sleep(for: .milliseconds(300))
    let after = try await bridge.listTerminals(cwd: cwd, workspaceId: workspace)
    print("[terminal] killed; terminals in \(cwd) after: \(after.count) (ours listed: \(after.contains { $0.id == terminal.id } ? "yes" : "no")); exit chunk: \(terminalChunks.value.contains { $0.hasPrefix("exit") } ? "yes" : "no")")
}

/// `--race-file <path>`: the --direct target (as LAN) and the file's pairing link (as relay) connect side
/// by side the way `HostSession` races routes (`RouteRace` over `attempt`, then `adopt`), then lists
/// agents on the winner. Read-only; prints timings, the decision and whether both reach one daemon.
func race(_ targets: [String], on bridge: PaseoBridge) async -> (RouteRace.Decision, [String], [String?]) {
    var race = RouteRace(count: targets.count)
    var lines = Array(repeating: "pending", count: targets.count)
    var servers = [String?](repeating: nil, count: targets.count)
    enum Event: Sendable { case done(Int, ServerInfo?, String?), window }
    let clientId = "paseo-probe-\(UUID().uuidString)"
    let decision: RouteRace.Decision = await withTaskGroup(of: Event.self) { group in
        for (index, target) in targets.enumerated() {
            group.addTask {
                do { return .done(index, try await bridge.attempt(slot: "race:\(index)", target: target, clientId: clientId, appVersion: "0.1.0"), nil) }
                catch { return .done(index, nil, error.localizedDescription) }
            }
        }
        var timing = false
        while let event = await group.next() {
            switch event {
            case .window: race.closeWindow()
            case .done(let index, let info, let error):
                race.record(index, connected: info != nil)
                lines[index] = info.map { "connected in \($0.connectMs ?? -1) ms (\($0.transport), daemon \($0.version ?? "?"))" }
                    ?? "failed (\(error ?? "?"))"
                servers[index] = info?.serverId
            }
            switch race.decision {
            case .pending: continue
            case .wait:
                if !timing {
                    timing = true
                    group.addTask { try? await Task.sleep(for: RouteRace.preferenceWindow); return .window }
                }
            case .chosen(let index):
                group.cancelAll()
                _ = try? await bridge.adopt(slot: "race:\(index)")
                return .chosen(index)
            case .allFailed:
                return .allFailed
            }
        }
        return .allFailed
    }
    return (decision, lines, servers)
}

let start = ContinuousClock.now
if let raceFile = value(after: "--race-file") {
    let relay = (try? String(contentsOfFile: raceFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    try await bridge.start()
    for (name, targets) in [("LAN + relay", [target, relay]), ("unreachable LAN + relay", ["127.0.0.1:9", relay])] {
        let raceStart = ContinuousClock.now
        let (decision, lines, servers) = await race(targets, on: bridge)
        print("[race: \(name)] decision \(decision) after \(ms(since: raceStart)) ms")
        for (index, line) in lines.enumerated() { print("  route \(index) (\(index == 0 ? "LAN" : "relay")): \(line)") }
        if let a = servers[0], let b = servers[1] { print("  same daemon: \(a == b ? "yes" : "no")") }
        if case .chosen = decision {
            try await bridge.listAgents()
            print("  adopted route lists agents=\(agentList.value.count)")
        }
    }
    try? await bridge.disconnect()
    await bridge.shutdown()
    exit(0)
}

do {
    try await bridge.start()
    let loaded = ms(since: start)
    let info = try await bridge.connect(target: target, clientId: "paseo-probe-\(UUID().uuidString)", appVersion: "0.1.0")
    let connected = ms(since: start)
    print("[\(label)] bundle loaded \(loaded) ms; connected \(connected) ms; transport=\(info.transport) daemon=\(info.version ?? "?")")
    if let dir = value(after: "--files") {
        try await probeFiles(dir)
        try? await bridge.disconnect()
        await bridge.shutdown()
        exit(0)
    }
    if let dir = value(after: "--terminal-roundtrip") {
        try await terminalRoundTrip(dir)
        try? await bridge.disconnect()
        await bridge.shutdown()
        exit(0)
    }

    let listStart = ContinuousClock.now
    try await bridge.listAgents()
    let agents = agentList.value
    let firstList = firstListAt.value.map { Int(($0 - start).components.seconds * 1000 + ($0 - start).components.attoseconds / 1_000_000_000_000_000) } ?? -1
    print("[\(label)] agents=\(agents.count) full list \(ms(since: listStart)) ms; first page shown \(firstList) ms after JSContext creation; all pages \(ms(since: start)) ms")
    print("[\(label)] buckets: \(histogram(agents.map(\.bucket.rawValue)))")
    print("[\(label)] projects=\(Set(agents.map(\.projectKey)).count) pendingPermissions=\(agents.reduce(0) { $0 + $1.pendingPermissions.count })")
    // Sub-agents: how many rows the plain list shows once children fold under listed parents; then
    // once each workspace's conversations fold under its newest too (what the app lists).
    let family = SubAgentFamily(agents)
    let children = agents.filter(\.isSubAgent)
    let subAgentRows = agents.filter { family.holder(of: $0) == nil }.count
    let parents = agents.compactMap { family.rollup(of: $0) }
    print("[\(label)] sub-agents=\(children.count) folded=\(agents.count - subAgentRows) top-level rows=\(subAgentRows) parents=\(parents.count) largest=\(parents.map(\.count).max() ?? 0) working=\(parents.reduce(0) { $0 + $1.running }) waiting=\(parents.reduce(0) { $0 + $1.needsInput })")
    let folded = ListArrangement.family(agents, options: ListOptions())
    let rows = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none)).flatMap(\.agents)
    let leads = rows.compactMap { row in folded.rollup(of: row).map { (row, $0) } }.filter { $0.1.isWorkspace }
    let workspaces = Set(agents.compactMap(\.pinKey)).count
    let loose = agents.filter { $0.workspaceId == nil }.count
    print("[\(label)] workspaces=\(workspaces) no-workspace=\(loose) rows before=\(subAgentRows) after=\(rows.count) workspace leads=\(leads.count) largest=\(leads.map(\.1.count).max() ?? 0) working=\(leads.reduce(0) { $0 + $1.1.running }) waiting=\(leads.reduce(0) { $0 + $1.1.needsInput })")
    if let top = leads.max(by: { $0.1.count < $1.1.count }) { print("[\(label)] largest workspace: \(top.0.displayTitle.prefix(30)) holds \(top.1.count)") }
    let recent = rows.sorted { $0.updatedAt > $1.updatedAt }.prefix(30)
    print("[\(label)] 30 most recent rows: \(Set(recent.map(\.displayTitle)).count) distinct titles, \(recent.compactMap(\.pinKey).count - Set(recent.compactMap(\.pinKey)).count) repeated workspaces")

    if arguments.contains("--projects") {
        // Read-only: the list's project switcher (pins aren't read here, so nothing goes first for them),
        // then what each project's scope shows as rows.
        let projects = ProjectScope.projects(agents, pinnedAt: [:], options: ListOptions())
        print("[\(label)] project scope: \(projects.count) projects, \(projects.reduce(0) { $0 + $1.count }) rows in all")
        for project in projects {
            let scoped = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(project: project.id)).flatMap(\.agents).count
            print("[\(label)]   \(project.name.prefix(28)): rows=\(project.count) scoped=\(scoped) running=\(project.running) waiting=\(project.needsInput) unread=\(project.unread) latest=\(Date(timeIntervalSince1970: project.latest / 1000).formatted(date: .abbreviated, time: .shortened))")
        }
    }

    if arguments.contains("--workspaces") {
        // Read-only: what the new-conversation workspace picker and the changes view would get for one
        // project (named like the argument, else the project with the most conversations). Counts only.
        let wanted = value(after: "--workspaces").flatMap { $0.hasPrefix("--") ? nil : $0.lowercased() }
        print("[\(label)] canWorkspaces=\(info.canWorkspaces.map(String.init) ?? "nil") canPin=\(info.canPin)")
        let options = try await bridge.launchOptions()
        let busiest = Dictionary(grouping: agents, by: \.projectKey).mapValues(\.count)
        let project = options.projects.first { p in wanted.map { p.name.lowercased().contains($0) } ?? false }
            ?? options.projects.max { (busiest[$0.key ?? $0.path] ?? 0) < (busiest[$1.key ?? $1.path] ?? 0) }
        guard let project else { print("[\(label)] no projects"); exit(1) }
        print("[\(label)] projects=\(options.projects.count) chosen kind=\(project.kind) conversations=\(busiest[project.key ?? project.path] ?? 0)")
        let started = ContinuousClock.now
        let choices = try await bridge.workspaceChoices(projectId: project.id)
        print("[\(label)] workspace choices=\(choices.count) kinds: \(histogram(choices.map(\.kind))) with branch=\(choices.filter { $0.branch != nil }.count) (\(ms(since: started)) ms)")
        let wtStart = ContinuousClock.now
        let wt = try await bridge.worktreeOptions(cwd: project.path)
        print("[\(label)] isGit=\(wt.isGit) currentBranch=\(wt.currentBranch != nil) baseRef=\(wt.baseRef != nil) worktrees=\(wt.worktrees.count) branches=\(wt.branches.count) (\(ms(since: wtStart)) ms)")
        let status = try await bridge.checkoutStatus(cwd: project.path)
        print("[\(label)] checkout isGit=\(status.isGit) dirty=\(status.isDirty.map(String.init) ?? "nil") ahead=\(status.ahead ?? -1) behind=\(status.behind ?? -1)")
        for mode in DiffMode.allCases where status.isGit {
            let diffStart = ContinuousClock.now
            do {
                let diff = try await bridge.checkoutDiff(cwd: project.path, mode: mode)
                let lines = diff.files.reduce(0) { $0 + $1.hunks.reduce(0) { $0 + $1.lines.count } }
                print("[\(label)] diff \(mode.rawValue): files=\(diff.files.count) +\(diff.files.reduce(0) { $0 + $1.additions }) -\(diff.files.reduce(0) { $0 + $1.deletions }) lines=\(lines) statuses: \(histogram(diff.files.map(\.status))) (\(ms(since: diffStart)) ms)")
            } catch {
                print("[\(label)] diff \(mode.rawValue) failed: \(error.localizedDescription)")
            }
        }
        try? await bridge.disconnect()
        await bridge.shutdown()
        exit(0)
    }

    if let wanted = value(after: "--images") {
        // Read-only: the images of the conversation titled like `wanted`, through the app's
        // own path (tail → Markdown rows → ImageSource → bridge.readImage → ImageIO). Prints counts,
        // kinds, byte sizes, pixel sizes and timings only.
        guard let agent = agents.first(where: { $0.displayTitle.contains(wanted) }) else {
            print("[\(label)] images: no conversation titled like the argument")
            exit(0)
        }
        watchedAgent.value = agent.id
        try await bridge.openTimeline(agentId: agent.id)
        var images: [TranscriptImage] = []
        for row in tailRows.value where row.kind == .assistant || row.kind == .user {
            var markdown = TranscriptMarkdown()
            markdown.update(id: row.id, text: row.text)
            images += markdown.rows.compactMap(\.image)
            if markdown.rows.contains(where: { $0.plainText.contains("[图片]") }) { print("[\(label)] images: placeholder text still present") }
        }
        print("[\(label)] images: tail rows=\(tailRows.value.count) markdown images=\(images.count)")
        for image in images.suffix(6) {
            let started = ContinuousClock.now
            switch ImageSource.resolve(image.source, cwd: agent.cwd) {
            case .file(let cwd, let path)?:
                do {
                    let data = try await bridge.readImage(cwd: cwd, path: path, maxBytes: ImageSource.maxBytes)
                    let source = CGImageSourceCreateWithData(data as CFData, nil)
                    let props = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
                    let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
                    print("  file cwd=\(cwd == "/" ? "/" : cwd == "~" ? "~" : "agent") bytes=\(data.count) pixels=\(w)x\(h) \(ms(since: started)) ms")
                } catch {
                    print("  file read failed: \(String(describing: error).prefix(80)) \(ms(since: started)) ms")
                }
            case .remote?: print("  remote URL")
            case .inline(let data, _)?: print("  inline bytes=\(data.count)")
            case nil: print("  unresolvable")
            }
        }
        // The oversize path: a 1-byte budget turns any of them into the "too large" error, then the listing size.
        if let last = images.last, case .file(let cwd, let path)? = ImageSource.resolve(last.source, cwd: agent.cwd) {
            do {
                _ = try await bridge.readImage(cwd: cwd, path: path, maxBytes: 1)
                print("  oversize check: read unexpectedly succeeded")
            } catch {
                let size = try? await bridge.fileSize(cwd: cwd, path: path)
                print("  oversize check: \(String(describing: error).localizedCaseInsensitiveContains("too large") ? "too large" : "other error") listed size=\(size.flatMap { $0 }.map(String.init) ?? "nil")")
            }
        }
        try? await bridge.disconnect()
        await bridge.shutdown()
        exit(0)
    }

    if let sweep = longestSweep {
        // Page each recent conversation back to its start (bounded), folding after every
        // page the way the conversation screen does; report the longest one in detail.
        struct Run { var openMs = 0; var tailRows = 0; var tailItems = 0; var lines: [String] = []; var rows = 0; var lost = 0; var maxFoldMs = 0.0; var complete = false }
        var runs: [Run] = []
        for agent in agents.sorted(by: { $0.updatedAt > $1.updatedAt }).prefix(sweep) {
            watchedAgent.value = agent.id
            var run = Run()
            let openStart = ContinuousClock.now
            try await bridge.openTimeline(agentId: agent.id)
            run.openMs = ms(since: openStart)
            var buffer = TimelineBuffer(epoch: "probe", rows: tailRows.value, hasOlder: true)
            var folded = grouped(buffer.rows)
            run.tailRows = buffer.rows.count
            run.tailItems = folded.items.count
            run.maxFoldMs = folded.ms
            var hasOlder = true
            var pages = 0
            while hasOlder && pages < 15 {
                let page = try await bridge.loadOlder(agentId: agent.id)
                pages += 1
                hasOlder = page.hasOlder
                if page.rows.isEmpty { break }
                let before = folded.items.map(\.id)
                buffer.prepend(page.rows, hasOlder: page.hasOlder)
                folded = grouped(buffer.rows)
                let ids = Set(folded.items.map(\.id))
                let lost = before.filter { !ids.contains($0) }.count
                run.lost += lost
                run.maxFoldMs = max(run.maxFoldMs, folded.ms)
                run.lines.append("page \(pages): +\(page.rows.count) rows → rows=\(buffer.rows.count) items=\(folded.items.count) fold \(String(format: "%.2f", folded.ms)) ms lost=\(lost)")
            }
            run.rows = buffer.rows.count
            run.complete = !hasOlder
            runs.append(run)
            print("[\(label)] sweep: open \(run.openMs) ms tail=\(run.tailRows) rows→\(run.tailItems) items; total rows=\(run.rows) pages=\(run.lines.count) complete=\(run.complete) lostIds=\(run.lost) maxFold \(String(format: "%.2f", run.maxFoldMs)) ms")
            try await bridge.closeTimeline(agentId: agent.id)
        }
        if let longest = runs.max(by: { $0.rows < $1.rows }) {
            print("[\(label)] longest: open \(longest.openMs) ms; tail \(longest.tailRows) rows → \(longest.tailItems) items")
            for line in longest.lines { print("[\(label)]   \(line)") }
        }
        print("[\(label)] all: previousItemIdsLost=\(runs.reduce(0) { $0 + $1.lost }) maxFold \(String(format: "%.2f", runs.map(\.maxFoldMs).max() ?? 0)) ms")
        try await bridge.disconnect()
        await bridge.shutdown()
        exit(0)
    }

    if let agentId = transcriptAgent {
        // Native transcript cost on this conversation (counts and timings only, no content):
        // projection of the whole history, a warm re-projection after one streamed append, and
        // streaming its longest reply by incremental vs full Markdown parsing.
        watchedAgent.value = agentId
        try await bridge.openTimeline(agentId: agentId)
        var buffer = TimelineBuffer(epoch: "probe", rows: tailRows.value, hasOlder: true)
        var pages = 0
        var hasOlder = true
        while hasOlder && pages < 15 {
            let page = try await bridge.loadOlder(agentId: agentId)
            pages += 1
            hasOlder = page.hasOlder
            if page.rows.isEmpty { break }
            buffer.prepend(page.rows, hasOlder: page.hasOlder)
        }
        try await bridge.closeTimeline(agentId: agentId)
        let items = TimelineGrouping.items(buffer.rows, isLatestTurnOpen: false)
        let workIDs = Set(items.compactMap { if case .work(let block) = $0 { block.id } else { nil } })
        let projector = TranscriptProjector()
        var projected: [TranscriptRow] = []
        let cold = elapsedMs { projected = projector.rows(for: TranscriptInput(items: items, isRunning: false)) }
        let warm = elapsedMs { _ = projector.rows(for: TranscriptInput(items: items, isRunning: false)) }
        var opened: [TranscriptRow] = []
        let open = elapsedMs { opened = TranscriptProjector().rows(for: TranscriptInput(items: items, isRunning: false, flipped: workIDs)) }
        print("[\(label)] transcript: rows=\(buffer.rows.count) pages=\(pages) complete=\(!hasOlder) items=\(items.count) work blocks=\(workIDs.count)")
        print("[\(label)] projection: cold \(fmt(cold)) ms → \(projected.count) transcript rows; warm (unchanged) \(fmt(warm)) ms; all folds open \(fmt(open)) ms → \(opened.count) rows")
        // Streaming the longest assistant reply, 12 UTF-16 units per batch.
        let replies = buffer.rows.filter { $0.kind == .assistant }
        // Every reply streamed in 12-unit batches must end equal to a full parse, with unique ids.
        var mismatched = 0, duplicateIDs = 0
        for reply in replies {
            let units = Array(reply.text.utf16)
            var incremental = TranscriptMarkdown()
            var end = 0
            while end < units.count {
                end = min(units.count, end + 12)
                incremental.update(id: "m", text: String(utf16CodeUnits: units, count: end))
                if Set(incremental.rows.map(\.id)).count != incremental.rows.count { duplicateIDs += 1 }
            }
            var full = TranscriptMarkdown()
            full.update(id: "m", text: reply.text)
            if incremental.rows != full.rows {
                mismatched += 1
                let a = incremental.rows, b = full.rows
                var why: [String] = []
                if a.count != b.count { why.append("count \(a.count)/\(b.count)") }
                for (x, y) in zip(a, b) where x != y {
                    if x.id != y.id { why.append("id"); }
                    if x.kind != y.kind { why.append("kind \(x.kind)/\(y.kind)") }
                    if x.runs != y.runs { why.append("runs") }
                    if x.cells != y.cells { why.append("cells") }
                    if x.presentation != y.presentation {
                        let mx = Mirror(reflecting: x.presentation).children.map { "\($0.label!)=\($0.value)" }
                        let my = Mirror(reflecting: y.presentation).children.map { "\($0.label!)=\($0.value)" }
                        why.append("presentation " + zip(mx, my).filter { $0 != $1 }.map { "\($0) vs \($1)" }.joined(separator: " "))
                        why.append("\(x.kind) at \(a.firstIndex(of: x) ?? -1)")
                    }
                    if x.level != y.level { why.append("level") }
                    break
                }
                print("[\(label)]   differs: \(why.joined(separator: ","))")
            }
        }
        print("[\(label)] incremental parity: \(replies.count) replies, \(mismatched) differ from a full parse, \(duplicateIDs) batches with duplicate ids")
        if let longest = replies.max(by: { $0.text.utf16.count < $1.text.utf16.count }) {
            let units = Array(longest.text.utf16)
            var steps: [String] = []
            var end = 0
            while end < units.count {
                end = min(units.count, end + 12)
                if let text = String(utf16CodeUnits: units, count: end) as String? { steps.append(text) }
            }
            var incremental = TranscriptMarkdown()
            var incMax = 0.0, incTotal = 0.0, fullMax = 0.0, fullTotal = 0.0
            for text in steps {
                let inc = elapsedMs { incremental.update(id: "m", text: text) }
                incTotal += inc; incMax = max(incMax, inc)
                let full = elapsedMs { var fresh = TranscriptMarkdown(); fresh.update(id: "m", text: text) }
                fullTotal += full; fullMax = max(fullMax, full)
            }
            print("[\(label)] stream: reply \(units.count) UTF-16 units, \(steps.count) batches; incremental parse total \(fmt(incTotal)) ms (max \(fmt(incMax)), mean \(fmt(incTotal / Double(steps.count)))); full re-parse total \(fmt(fullTotal)) ms (max \(fmt(fullMax)), mean \(fmt(fullTotal / Double(steps.count))))")
            // Warm whole-conversation re-projection while the last reply grows (what the worker does per batch).
            var rows = buffer.rows
            rows.append(TimelineRow(id: "probe-reply", seq: (rows.last?.seq ?? 0) + 1, kind: .assistant, text: "", time: rows.last?.time ?? 0))
            var perBatch: [Double] = []
            for text in steps.prefix(120) {
                rows[rows.count - 1].text = text
                let liveItems = TimelineGrouping.items(rows, isLatestTurnOpen: true)
                perBatch.append(elapsedMs { _ = projector.rows(for: TranscriptInput(items: liveItems, isRunning: true)) })
            }
            let sorted = perBatch.sorted()
            print("[\(label)] live re-projection per batch (whole conversation, warm): median \(fmt(sorted[sorted.count / 2])) ms, max \(fmt(sorted.last ?? 0)) ms over \(sorted.count) batches")
        }
        try await bridge.disconnect()
        await bridge.shutdown()
        exit(0)
    }

    guard let recent = agents.max(by: { $0.updatedAt < $1.updatedAt }) else {
        print("[\(label)] no agents; skipping timeline")
        exit(0)
    }
    watchedAgent.value = recent.id
    let timelineStart = ContinuousClock.now
    try await bridge.openTimeline(agentId: recent.id)
    let elapsed = ms(since: timelineStart)
    // The reset event is posted just before the reply, so it has been delivered by now.
    let tail = tailRows.value
    var opens = 1
    print("[\(label)] tail timeline: rows=\(tail.count) \(elapsed) ms; agent bucket=\(recent.bucket.rawValue)")
    print("[\(label)] row kinds: \(histogram(tail.map(\.kind.rawValue)))")
    let olderStart = ContinuousClock.now
    let older = try await bridge.loadOlder(agentId: recent.id)
    let overlap = Set(older.rows.map(\.id)).intersection(tail.map(\.id)).count
    let ordered = (older.rows.last?.seq ?? -1) < (tail.first?.seq ?? Int.max)
    print("[\(label)] older page: rows=\(older.rows.count) hasOlder=\(older.hasOlder) overlap=\(overlap) orderedBeforeTail=\(ordered) \(ms(since: olderStart)) ms")

    print("[\(label)] watching live updates for \(watchSeconds) s…")
    let deadline = ContinuousClock.now + .seconds(watchSeconds)
    var follows = 0
    while ContinuousClock.now < deadline {
        try await Task.sleep(for: .seconds(1))
        guard follows < 2, let next = newlyRunning.value.first else { continue }
        newlyRunning.value.removeAll()
        follows += 1
        try await bridge.closeTimeline(agentId: watchedAgent.value!)
        watchedAgent.value = next
        let count = try await bridge.openTimeline(agentId: next)
        opens += 1
        print("[\(label)] following newly running agent #\(follows): rows=\(count)")
    }
    print("[\(label)] live: timelineBatches=\(counter["timelineBatches"]) rowsInBatches=\(counter["timelineRows"]) resets=\(counter["timelineResets"] - opens) errors=\(counter["timelineErrors"]) agentBatches=\(counter["agentBatches"]) agentUpserts=\(counter["agentUpserts"])")

    try await bridge.closeTimeline(agentId: watchedAgent.value!)
    let disconnectStart = ContinuousClock.now
    try await bridge.disconnect()
    await bridge.shutdown()
    print("[\(label)] disconnected cleanly in \(ms(since: disconnectStart)) ms; connection events: connecting=\(counter["connection.connecting"]) connected=\(counter["connection.connected"]) disconnected=\(counter["connection.disconnected"]) disposed=\(counter["connection.disposed"])")
} catch {
    print("[\(label)] FAILED after \(ms(since: start)) ms: \(error.localizedDescription)")
    await bridge.shutdown()
    exit(1)
}

final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
#else
print("paseo-probe runs on macOS only")
#endif
