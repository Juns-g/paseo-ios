import Foundation
import Testing
import PaseoLiveActivity
@testable import PaseoCore

@Test func pushTokensUseTheDaemonsFormats() {
    let token = Data([0x0a, 0xff, 0x00, 0x7b])
    #expect(PushToken.device(token, environment: .sandbox) == "apns:sandbox:0aff007b")
    #expect(PushToken.device(token, environment: .production) == "apns:production:0aff007b")
    #expect(PushToken.liveActivity(token, for: AgentRef(hostID: UUID(), agentId: "A1-B2"), environment: .production) == "apns-la:production:A1-B2:0aff007b")
}

@Test func pushEnvironmentFromTheProvisioningProfile() {
    func profile(_ aps: String?) -> Data {
        let entitlement = aps.map { "<key>aps-environment</key><string>\($0)</string>" } ?? ""
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Entitlements</key><dict>\(entitlement)\
        <key>application-identifier</key><string>T.page.juns.paseo</string></dict></dict></plist>
        """
        // CMS envelope bytes around the plist, as in a real profile.
        return Data([0x30, 0x82, 0x01]) + Data(plist.utf8) + Data([0x00, 0xa0])
    }
    #expect(PushEnvironment.detect(provisioningProfile: profile("development")) == .sandbox)
    #expect(PushEnvironment.detect(provisioningProfile: profile("production")) == .production)
    #expect(PushEnvironment.detect(provisioningProfile: profile(nil)) == nil)
    // TestFlight / App Store: no embedded profile.
    #expect(PushEnvironment.detect(provisioningProfile: nil) == .production)
}

@Test func pushTargetReadsTheForksTopLevelKeys() {
    let target = PushTarget(userInfo: ["aps": ["alert": "x"], "serverId": "srv_1", "agentId": "a1", "workspaceId": "", "reason": "permission"])
    #expect(target.serverId == "srv_1")
    #expect(target.agentId == "a1")
    #expect(target.workspaceId == nil)
    #expect(PushTarget(userInfo: ["serverId": "s", "terminalId": "t", "cwd": "/tmp"]).terminalId == "t")
}

@Test func routeLabelsTellTailscaleFromLAN() {
    #expect(RouteLabel(kind: .direct, target: "192.168.1.20:6767") == .lan)
    #expect(RouteLabel(kind: .direct, target: "100.101.102.103:6767") == .tailscale)
    #expect(RouteLabel(kind: .direct, target: "ws://100.64.0.1:6767/ws?password=x") == .tailscale)
    #expect(RouteLabel(kind: .direct, target: "100.128.0.1:6767") == .lan)
    #expect(RouteLabel(kind: .direct, target: "wss://test.tail1234.ts.net:6767") == .tailscale)
    #expect(RouteLabel(kind: .direct, target: "ws://user:pw@[fd7a:115c:a1e0::1]:6767") == .tailscale)
    #expect(RouteLabel(kind: .direct, target: "example.local:6767") == .lan)
    #expect(RouteLabel(kind: .pairing, target: "https://app.paseo.sh/#offer") == .relay)
    #expect(RouteLabel(kind: .direct, target: nil) == .lan)
}

@Test func aPinnedRouteIsTheOnlyCandidate() {
    let lan = HostRoute(kind: .direct), relay = HostRoute(kind: .pairing)
    let routes = [(route: lan, target: "a"), (route: relay, target: "b")]
    #expect(RoutePlan.candidates(routes, pinned: nil).map(\.route) == [lan, relay])
    #expect(RoutePlan.candidates(routes, pinned: relay.id).map(\.route) == [relay])
    // A pinned route that was removed falls back to all.
    #expect(RoutePlan.candidates(routes, pinned: UUID()).count == 2)
}

@Test func pinnedRouteSurvivesSavingAndOldHostsDecode() throws {
    var host = HostConfig(id: UUID(), name: "mini", routes: [HostRoute(kind: .direct), HostRoute(kind: .pairing)])
    host.pinnedRouteID = host.routes[1].id
    let decoded = try JSONDecoder().decode(HostConfig.self, from: JSONEncoder().encode(host))
    #expect(decoded.pinnedRouteID == host.routes[1].id)
    let old = #"{"id":"\#(UUID().uuidString)","name":"x","kind":"direct","isEnabled":true}"#
    #expect(try JSONDecoder().decode(HostConfig.self, from: Data(old.utf8)).pinnedRouteID == nil)
}

@Test func activityStateDecodesTheDaemonsContentState() throws {
    let ms = #"{"status":"waiting","agentTitle":"修复登录","hostName":"mini","detail":"Bash: rm -rf build","updatedAt":1796786220000}"#
    let a = try JSONDecoder().decode(AgentActivityState.self, from: Data(ms.utf8))
    #expect(a.status == .waiting && a.detail == "Bash: rm -rf build" && a.updatedAt == 1_796_786_220)
    let iso = #"{"status":"done","agentTitle":"t","hostName":"h","updatedAt":"2026-12-09T03:17:00.000Z"}"#
    #expect(try JSONDecoder().decode(AgentActivityState.self, from: Data(iso.utf8)).updatedAt == 1_796_786_220)
    let odd = #"{"status":"compacting","agentTitle":"t","hostName":"h","updatedAt":1796786220}"#
    #expect(try JSONDecoder().decode(AgentActivityState.self, from: Data(odd.utf8)).status == .running)
    // Round trip (ActivityKit stores the state as JSON).
    let back = try JSONDecoder().decode(AgentActivityState.self, from: JSONEncoder().encode(a))
    #expect(back == a)
}

@Test func agentLinksRoundTrip() {
    let url = AgentLink.url(hostID: "H-1", agentId: "agent-2")!
    #expect(url.absoluteString == "paseo://agent/H-1/agent-2")
    #expect(AgentLink.parse(url)?.agentId == "agent-2")
    #expect(AgentLink.parse(URL(string: "https://agent/H/a")!) == nil)
}

private func agent(status: String, bucket: StatusBucket, pending: [PermissionRequest] = [], error: String? = nil,
                   typed: Double? = nil) -> AgentSummary {
    AgentSummary(
        id: "a", title: "修复登录", provider: "claude", model: nil, cwd: "/r", projectKey: "/r", projectName: "r",
        workspaceName: nil, status: status, bucket: bucket, createdAt: 0, updatedAt: 0, lastUserMessageAt: typed,
        lastError: error, archivedAt: nil, workspaceId: nil, branch: nil, labels: [:], parentAgentId: nil,
        attentionReason: nil, modeId: nil, modes: [], thinkingOptionId: nil, contextUsedTokens: nil,
        contextMaxTokens: nil, pendingPermissions: pending)
}

@Test func activityStateFollowsTheConversation() throws {
    let now = Date(timeIntervalSince1970: 2_000)
    let running = AgentActivityState(agent: agent(status: "running", bucket: .running, typed: 1_500_000), hostName: "mini", now: now)
    #expect(running.status == .running && running.updatedAt == 1_500)
    // The clock keeps its start across updates.
    let later = AgentActivityState(agent: agent(status: "running", bucket: .running), hostName: "mini", previous: running, now: now)
    #expect(later.updatedAt == 1_500 && !later.differs(from: running))
    let request = try JSONDecoder().decode(PermissionRequest.self, from: Data(#"{"id":"p","kind":"tool","title":"Bash","actions":[],"canAllowForSession":false}"#.utf8))
    let waiting = AgentActivityState(agent: agent(status: "running", bucket: .needsInput, pending: [request]), hostName: "mini", now: now)
    #expect(waiting.status == .waiting && waiting.detail == "Bash" && waiting.differs(from: running))
    #expect(AgentActivityState(agent: agent(status: "error", bucket: .failed, error: "boom"), hostName: "m", now: now).status == .error)
    #expect(AgentActivityState(agent: agent(status: "idle", bucket: .attention), hostName: "m", now: now).status.isFinal)
}

@Test func liveActivityRecognisesPendingWithoutInlineDetailsAndInitialising() {
    let waiting = AgentActivityState(agent: agent(status: "running", bucket: .needsInput), hostName: "fixture")
    #expect(waiting.status == .waiting)
    let startup = AgentActivityState(agent: agent(status: "initializing", bucket: .done), hostName: "fixture")
    #expect(startup.status == .running)
}
