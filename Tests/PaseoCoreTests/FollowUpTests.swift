import Foundation
import Testing
@testable import PaseoCore

private let host = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
private let ref = AgentRef(hostID: host, agentId: "a")

// MARK: - Send behaviour

@Test func sendBehaviourFollowsTheSettingAndItsLongPress() {
    // Idle: always a plain send (steer unless the setting interrupts).
    #expect(SendBehavior.queue.decide(isRunning: false, hasPendingPermission: false) == .send(steer: true))
    #expect(SendBehavior.interrupt.decide(isRunning: false, hasPendingPermission: false) == .send(steer: false))
    // Running.
    #expect(SendBehavior.steer.decide(isRunning: true, hasPendingPermission: false) == .send(steer: true))
    #expect(SendBehavior.interrupt.decide(isRunning: true, hasPendingPermission: false) == .send(steer: false))
    #expect(SendBehavior.queue.decide(isRunning: true, hasPendingPermission: false) == .queue)
    // The long press swaps queueing and sending; sending now from the queue setting interrupts.
    #expect(SendBehavior.steer.decide(isRunning: true, hasPendingPermission: false, alternate: true) == .queue)
    #expect(SendBehavior.queue.decide(isRunning: true, hasPendingPermission: false, alternate: true) == .send(steer: false))
    // A pending permission parks the turn, so nothing queues behind it.
    #expect(SendBehavior.queue.decide(isRunning: true, hasPendingPermission: true) == .send(steer: false))
    #expect(SendBehavior.steer.alternateTitle(isRunning: true, hasPendingPermission: true) == nil)
    #expect(SendBehavior.steer.alternateTitle(isRunning: false, hasPendingPermission: false) == nil)
    #expect(SendBehavior.queue.alternateTitle(isRunning: true, hasPendingPermission: false) != nil)
}

// MARK: - Queue

@Test func onlyTheReadyServerQueueHeadCanBePromoted() {
    let a = ServerQueue.Item(id: "a", text: "one", dispatching: false, attachmentCount: 0)
    let b = ServerQueue.Item(id: "b", text: "two", dispatching: false, attachmentCount: 0)
    var queue = ServerQueue(status: "ready", held: false, items: [a, b])
    #expect(queue.promotableItem == a)
    queue.items[0].dispatching = true
    #expect(queue.promotableItem == nil)
    queue.items.removeFirst()
    queue.held = true
    #expect(queue.promotableItem == b)
    queue.status = "syncing"
    #expect(queue.promotableItem == nil)
}

@Test func queueSendsOneAtATimeOnlyWhenIdle() throws {
    var queue = FollowUpQueue()
    let blank = queue.enqueue("  ")
    #expect(blank == nil)
    let first = try #require(queue.enqueue(" one ") as QueuedMessage?)
    queue.enqueue("two")
    #expect(first.text == "one")
    let whileRunning = queue.takeNext(isRunning: true, hasPendingPermission: false)
    let whileAsking = queue.takeNext(isRunning: false, hasPendingPermission: true)
    #expect(whileRunning == nil && whileAsking == nil)
    let next = queue.takeNext(isRunning: false, hasPendingPermission: false)
    #expect(next?.id == first.id)
    // One in flight at a time.
    let another = queue.takeNext(isRunning: false, hasPendingPermission: false)
    #expect(another == nil)
    queue.delivered(first.id)
    #expect(queue.items.map(\.text) == ["two"])
    #expect(!queue.isEmpty)
}

@Test func failedMessageReturnsToTheFrontAndPausesTheQueue() throws {
    var queue = FollowUpQueue()
    let first = try #require(queue.enqueue("one") as QueuedMessage?)
    queue.enqueue("two")
    _ = queue.takeNext(isRunning: false, hasPendingPermission: false)
    queue.failed(first.id, error: "offline")
    #expect(queue.items.map(\.text) == ["one", "two"])
    #expect(queue.items[0].error == "offline")
    #expect(queue.paused == .failed)
    let held = queue.takeNext(isRunning: false, hasPendingPermission: false)
    #expect(held == nil)
    // 重试 keeps the same id, so the daemon's receipt makes the retry idempotent.
    queue.resume()
    #expect(queue.items[0].error == nil)
    let retried = queue.takeNext(isRunning: false, hasPendingPermission: false)
    #expect(retried?.id == first.id)
}

@Test func stoppingPausesAndEditingOrSteeringTakesAMessageOut() throws {
    var queue = FollowUpQueue()
    queue.pause()
    #expect(queue.paused == nil, "nothing to hold")
    let first = try #require(queue.enqueue("one") as QueuedMessage?)
    let second = try #require(queue.enqueue("two") as QueuedMessage?)
    queue.pause()
    #expect(queue.paused == .stopped)
    let held = queue.takeNext(isRunning: false, hasPendingPermission: false)
    #expect(held == nil)
    // 立即引导 goes ahead of the rest, paused or not.
    let steered = queue.take(second.id)
    #expect(steered?.text == "two")
    let blocked = queue.take(first.id)
    #expect(blocked == nil, "one at a time")
    queue.delivered(second.id)
    // Taking the last one back into the composer clears the pause too.
    let edited = queue.remove(first.id)
    #expect(edited?.text == "one")
    #expect(queue.isEmpty && queue.paused == nil)
}

private func agentFixture(_ id: String = "a", running: Bool, pending: [PermissionRequest] = [], updated: Double = 1,
                          bucket: StatusBucket? = nil, reason: String? = nil) -> AgentSummary {
    AgentSummary(
        id: id, title: id, provider: "claude", model: nil, cwd: "/", projectKey: "/p", projectName: "p",
        workspaceName: nil, status: running ? "running" : "idle", bucket: bucket ?? (running ? .running : .done),
        createdAt: 0, updatedAt: updated, lastUserMessageAt: nil, lastError: nil, archivedAt: nil, workspaceId: "w",
        branch: nil, labels: [:], parentAgentId: nil, attentionReason: reason, modeId: nil, modes: [], thinkingOptionId: nil,
        contextUsedTokens: nil, contextMaxTokens: nil, pendingPermissions: pending)
}

@MainActor
@Test func theEndOfATurnSendsTheQueueOnItsOwnHost() async throws {
    let defaults = UserDefaults(suiteName: "paseo.tests.\(UUID().uuidString)")!
    let store = AppStore(appVersion: "test", hostStore: HostStore(defaults: defaults))
    let session = store.addTestSession(HostConfig(id: host, name: "Mac mini", kind: .direct))
    session.handle(.agents(reset: true, upserts: [agentFixture(running: true)], removals: []))
    #expect(try await store.submit("later", to: ref, behavior: .queue) == .queued)
    #expect(store.queues[ref]?.items.map(\.text) == ["later"])
    // The same agent id on another host is another conversation with no queue.
    #expect(store.queues[AgentRef(hostID: UUID(), agentId: "a")] == nil)

    // The turn ends: the queue sends. This test session is read-only, so the send fails, and the
    // message comes back with its error and holds the queue (no automatic retry).
    session.handle(.agents(reset: false, upserts: [agentFixture(running: false, updated: 2)], removals: []))
    for _ in 0..<50 where store.queues[ref]?.paused == nil { await Task.yield() }
    #expect(store.queues[ref]?.paused == .failed)
    #expect(store.queues[ref]?.items.first?.error != nil)
}

// MARK: - Question and approval cards

private func request(_ id: String, _ question: String = "Which?") -> PermissionRequest {
    PermissionRequest(id: id, kind: "question", title: "Question",
                      questions: [PermissionQuestion(header: "Pick", question: question, options: [], multiSelect: false,
                                                     allowOther: true, allowEmpty: false, placeholder: nil, dismissLabel: nil)])
}

@Test func answeringHidesOnlyThatCard() throws {
    var tracker = PromptTracker()
    let first = request("r1"), second = request("r2")
    tracker.observe(ref, pending: [first, second])
    let token = try #require(tracker.token(for: "r1", of: ref))
    tracker.markAnswered("r1", of: ref, token: token)
    // The next request shows at once, before the daemon drops the answered one.
    #expect(tracker.visible([first, second], of: ref).map(\.id) == ["r2"])
    // Another conversation (or host) with the same request id is unaffected.
    let other = AgentRef(hostID: UUID(), agentId: "a")
    tracker.observe(other, pending: [first])
    #expect(tracker.visible([first], of: other).map(\.id) == ["r1"])
}

@Test func aReusedRequestIdGetsAFreshCard() throws {
    var tracker = PromptTracker()
    tracker.observe(ref, pending: [request("r1")])
    let asked = try #require(tracker.token(for: "r1", of: ref))
    tracker.markAnswered("r1", of: ref, token: asked)
    // Same content re-sent: still the answered card, still hidden.
    tracker.observe(ref, pending: [request("r1")])
    #expect(tracker.visible([request("r1")], of: ref).isEmpty)
    // The id comes back asking something else: a new card.
    tracker.observe(ref, pending: [request("r1", "Another?")])
    let replaced = try #require(tracker.token(for: "r1", of: ref))
    #expect(replaced != asked)
    #expect(tracker.visible([request("r1", "Another?")], of: ref).count == 1)
    // A late answer for the old card doesn't hide the new one.
    tracker.markAnswered("r1", of: ref, token: asked)
    #expect(tracker.visible([request("r1", "Another?")], of: ref).count == 1)
    // Cleared, then asked again with the same id and content: shown again.
    tracker.markAnswered("r1", of: ref, token: replaced)
    tracker.observe(ref, pending: [])
    tracker.observe(ref, pending: [request("r1", "Another?")])
    #expect(tracker.visible([request("r1", "Another?")], of: ref).count == 1)
}

@MainActor
@Test func cardsFollowTheDaemonListPerHost() throws {
    let defaults = UserDefaults(suiteName: "paseo.tests.\(UUID().uuidString)")!
    let store = AppStore(appVersion: "test", hostStore: HostStore(defaults: defaults))
    let session = store.addTestSession(HostConfig(id: host, name: "Mac mini", kind: .direct))
    session.handle(.agents(reset: true, upserts: [agentFixture(running: true, pending: [request("r1")])], removals: []))
    let agent = try #require(store.agent(ref))
    let cards = store.openPrompts(for: agent)
    #expect(cards.map(\.request.id) == ["r1"])
    #expect(cards[0].token != "r1", "keyed by appearance, not only by id")
}

// MARK: - Favourites and the new-chat default

private func provider(_ id: String, models: [String], defaultModel: String? = nil, usable: Bool = true) -> ProviderInfo {
    ProviderInfo(id: id, label: id, status: usable ? "ready" : "loading", enabled: true, defaultModeId: "default",
                 modes: [AgentMode(id: "default", label: "Default"), AgentMode(id: "plan", label: "Plan")],
                 models: models.map { ModelInfo(id: $0, label: $0, isDefault: $0 == defaultModel, defaultThinkingOptionId: nil,
                                                thinkingOptions: [ThinkingOption(id: "low", label: "Low"), ThinkingOption(id: "high", label: "High")]) })
}

@Test func favouritesComeFirstInTheOrderTheyWereStarred() {
    var preferences = LaunchPreferences()
    let models = provider("claude", models: ["a", "b", "c", "d"]).models
    preferences.toggleFavorite("c", of: "claude")
    preferences.toggleFavorite("a", of: "claude")
    preferences.toggleFavorite("gone", of: "claude")
    preferences.toggleFavorite("b", of: "codex")
    let arranged = preferences.arrange(models, of: "claude")
    #expect(arranged.favorites.map(\.id) == ["c", "a"])
    #expect(arranged.others.map(\.id) == ["b", "d"])
    preferences.toggleFavorite("c", of: "claude")
    #expect(preferences.arrange(models, of: "claude").favorites.map(\.id) == ["a"])
    #expect(preferences.isFavorite("b", of: "codex") && !preferences.isFavorite("b", of: "claude"))
}

@Test func newChatsStartFromTheLastChoiceWhereTheHostStillOffersIt() throws {
    let claude = provider("claude", models: ["opus", "sonnet"], defaultModel: "sonnet")
    let codex = provider("codex", models: ["gpt"], defaultModel: "gpt")
    var preferences = LaunchPreferences()
    // Nothing remembered: the first usable provider and its defaults.
    #expect(preferences.choice(among: [claude, codex]) == LaunchChoice(provider: "claude", model: "sonnet", mode: "default", thinking: nil))
    preferences.remember(LaunchChoice(provider: "codex", model: "gpt", mode: "plan", thinking: "high"))
    #expect(preferences.choice(among: [claude, codex]) == LaunchChoice(provider: "codex", model: "gpt", mode: "plan", thinking: "high"))
    // That provider isn't usable on this host (still loading): fall back, keeping the other's defaults.
    let loading = provider("codex", models: ["gpt"], usable: false)
    #expect(preferences.choice(among: [claude, loading]).provider == "claude")
    // The remembered model is gone: the provider's default, and its thinking falls back too.
    let renamed = provider("codex", models: ["gpt-2"], defaultModel: "gpt-2")
    #expect(preferences.choice(among: [renamed]) == LaunchChoice(provider: "codex", model: "gpt-2", mode: "plan", thinking: nil))
    // Round-trips through storage.
    let defaults = UserDefaults(suiteName: "paseo.tests.\(UUID().uuidString)")!
    preferences.toggleFavorite("opus", of: "claude")
    preferences.save(to: defaults)
    #expect(LaunchPreferences.load(from: defaults) == preferences)
}

// MARK: - Seen attention

@Test func anOpenedFinishReadsAsSeenUntilANewerOne() {
    var seen = SeenAttention()
    let finished = agentFixture(running: false, updated: 10, bucket: .attention, reason: "finished")
    let viewed = seen.view(finished)
    #expect(viewed)
    #expect(seen.apply(finished).bucket == .done)
    #expect(!seen.apply(finished).isUnread)
    // A newer finish shows again, and the old episode is forgotten.
    let newer = agentFixture(running: false, updated: 20, bucket: .attention, reason: "finished")
    #expect(seen.apply(newer).bucket == .attention)
    let prunedNewer = seen.prune(newer)
    #expect(prunedNewer && seen.viewed.isEmpty)
    // A permission keeps its attention until answered.
    let asking = agentFixture(running: true, pending: [request("r1")], updated: 5, bucket: .needsInput, reason: "permission")
    let viewedAsking = seen.view(asking)
    #expect(!viewedAsking)
    // The daemon cleared it: nothing to keep.
    seen.view(finished)
    let prunedCleared = seen.prune(agentFixture(running: false, updated: 10))
    #expect(prunedCleared && seen.viewed.isEmpty)
}

@MainActor
@Test func workspaceTitlesAndSubAgentTitlesReachTheList() throws {
    let defaults = UserDefaults(suiteName: "paseo.tests.\(UUID().uuidString)")!
    let store = AppStore(appVersion: "test", hostStore: HostStore(defaults: defaults))
    let session = store.addTestSession(HostConfig(id: host, name: "Mac mini", kind: .direct))
    var parent = agentFixture(running: false)
    parent.workspaceName = "Old"
    var child = agentFixture("child", running: false)
    child.workspaceName = "Old"
    child.title = "Review the diff"
    child.parentAgentId = "a"
    session.handle(.agents(reset: true, upserts: [parent, child], removals: []))
    #expect(store.agent(ref)?.displayTitle == "Old")
    // A sub-agent shares the workspace; its own title tells it apart.
    #expect(store.agent(AgentRef(hostID: host, agentId: "child"))?.displayTitle == "Review the diff")
    session.handle(.workspaceName(workspaceId: "w", name: "New title"))
    #expect(store.agent(ref)?.displayTitle == "New title")
}
