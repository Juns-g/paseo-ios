import Foundation
import Testing
@testable import PaseoCore

private let mac = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!

private func agent(_ id: String, cwd: String, workspace: String?, updated: Double, typed: Double? = nil,
                   name: String? = nil, archived: Bool = false) -> AgentSummary {
    AgentSummary(
        id: id, title: id, provider: "claude", model: nil, cwd: cwd, projectKey: cwd, projectName: "proj",
        workspaceName: name, status: "idle", bucket: .done, createdAt: 0, updatedAt: updated,
        lastUserMessageAt: typed, lastError: nil, archivedAt: archived ? 1 : nil, workspaceId: workspace, branch: "main",
        labels: [:], parentAgentId: nil, attentionReason: nil, modeId: nil, modes: [], thinkingOptionId: nil,
        contextUsedTokens: nil, contextMaxTokens: nil, pendingPermissions: [])
}

@Test func recentPlacesAreOnePerDirectoryNewestFirst() {
    // This fixture simulates the case where every conversation has its own workspace in the same checkout.
    let places = WorkspacePlace.recent([
        agent("a", cwd: "/Users/me/code/example-workspace", workspace: "w1", updated: 10, name: "🤖 整理项目文档"),
        agent("b", cwd: "/Users/me/code/example-workspace/", workspace: "w2", updated: 50, name: "📱 检查测试设备连接"),
        agent("c", cwd: "/Users/me/code/example-workspace", workspace: "w3", updated: 40, name: "拆分演示 PR"),
        agent("d", cwd: "/Users/me/code/other", workspace: "w4", updated: 30),
        agent("e", cwd: "/tmp/loose", workspace: nil, updated: 5, typed: 60),
        agent("f", cwd: "/gone", workspace: "w9", updated: 99, archived: true),
    ], hostID: mac)
    #expect(places.map(\.cwd) == ["/tmp/loose", "/Users/me/code/example-workspace", "/Users/me/code/other"])
    // Named by the folder, never by a conversation title.
    #expect(places.map(\.title) == ["loose", "example-workspace", "other"])
    // The directory's newest conversation lends its workspace (new terminals join it) and branch.
    #expect(places[1].workspaceId == "w2")
    #expect(places[1].branch == "main")
    #expect(places[0].workspaceId == nil)
}

@Test func aConversationsPlaceIsItsDirectorysEntry() {
    let recent = WorkspacePlace.recent([
        agent("a", cwd: "/repo", workspace: "w1", updated: 50),
        agent("b", cwd: "/repo", workspace: "w2", updated: 10),
    ], hostID: mac)
    // The ⋯ shortcut from the older conversation lands on the same (single) menu entry.
    let handedOver = WorkspacePlace(agent: agent("b", cwd: "/repo/", workspace: "w2", updated: 10), hostID: mac)
    #expect(recent.count == 1)
    #expect(recent.contains(handedOver))
    #expect(handedOver.id == recent[0].id)
    #expect(handedOver.title == "repo")
}

@Test func placeIdentityIsHostAndDirectory() {
    let a = WorkspacePlace(hostID: mac, cwd: "/repo", workspaceId: "w1", projectName: "p", activity: 1)
    let b = WorkspacePlace(hostID: mac, cwd: "/repo/", workspaceId: "w2", projectName: "p", activity: 9)
    #expect(a == b)
    #expect(a.id == b.id)
    #expect(a != WorkspacePlace(hostID: UUID(), cwd: "/repo", workspaceId: "w1", projectName: "p"))
    #expect(a != WorkspacePlace(hostID: mac, cwd: "/repo2", workspaceId: "w1", projectName: "p"))
    #expect(WorkspacePlace(hostID: mac, cwd: "/", workspaceId: nil, projectName: "p").title == "/")
}

@Test func hostOverviewDecodesThePluginShapeAndFormats() throws {
    let json = #"""
    {"sampledAt":"2026-12-09T03:00:00Z","host":{"hostname":"example-host","platform":"darwin","osRelease":"27.3.0","osVersion":"x","arch":"arm64","machine":"arm64","uptimeSeconds":273600},
     "cpu":{"model":"M4","cores":10,"speedMHz":0,"usagePercent":12.5,"perCorePercent":[],"sampleWindowMs":300,"loadAverage":[1.5,1.2,1]},
     "memory":{"totalBytes":17179869184,"usedBytes":8589934592,"availableBytes":8589934592,"source":"vm_stat"},
     "disks":[{"role":"root","path":"/","totalBytes":1000,"freeBytes":400,"availableBytes":300,"usedBytes":600}],
     "versions":{"daemon":"0.18.2","node":"24.1.0","v8":"13"},
     "providers":[{"id":"claude","label":"Claude","status":"ready","enabled":true}]}
    """#
    let o = try JSONDecoder().decode(HostOverview.self, from: Data(json.utf8))
    #expect(o.cpu.cores == 10)
    #expect(o.providers.first?.label == "Claude")
    #expect(HostOverview.fraction(o.memory.usedBytes, of: o.memory.totalBytes) == 0.5)
    #expect(HostOverview.fraction(5, of: 0) == 0)
    #expect(HostOverview.uptime(o.host.uptimeSeconds) == "3天4小时")
    #expect(HostOverview.uptime(4 * 3600 + 12 * 60) == "4小时12分")
    #expect(HostOverview.uptime(59) == "0分")
}
