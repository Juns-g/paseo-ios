import Foundation
import Testing
@testable import PaseoCore

private func agent(_ id: String, project: String = "p1", bucket: StatusBucket = .done, updated: Double, created: Double = 0,
                   title: String? = nil, workspace: String? = nil, labels: [String: String] = [:]) -> AgentSummary {
    AgentSummary(
        id: id, title: title ?? id, provider: "claude", model: nil, cwd: "/", projectKey: project, projectName: project.uppercased(),
        workspaceName: nil, status: bucket == .running ? "running" : "idle", bucket: bucket, createdAt: created, updatedAt: updated,
        lastUserMessageAt: nil, lastError: nil, archivedAt: nil, workspaceId: workspace ?? "w-\(id)", branch: nil, labels: labels,
        parentAgentId: nil, attentionReason: bucket == .attention ? "finished" : nil, modeId: nil, modes: [], thinkingOptionId: nil,
        contextUsedTokens: nil, contextMaxTokens: nil, pendingPermissions: [])
}

private func layout(_ sections: [ListSection]) -> [String] {
    sections.map { "\($0.id)=\($0.agents.map(\.id).joined(separator: ","))" }
}

@Test func projectsOrderByNewestActivityAndPinsLeaveTheirSection() {
    let agents = [
        agent("a", project: "p1", updated: 10), agent("b", project: "p2", updated: 30),
        agent("c", project: "p1", updated: 20), agent("d", project: "p2", updated: 5),
    ]
    // Pinned follows the list's sort (recent activity), not pin order, so its times read in order.
    let sections = ListArrangement.sections(agents, pinnedAt: ["w-a": 1, "w-d": 2], options: ListOptions(grouping: .project))
    #expect(layout(sections) == ["pinned=a,d", "project:p2=b", "project:p1=c"])
    #expect(sections[1].title == "P2")
}

@Test func liveGroupingIsTheDefaultAndSplitsWorkingFromFinished() {
    let agents = [
        agent("done", updated: 50), agent("run", bucket: .running, updated: 10), agent("ask", bucket: .needsInput, updated: 20),
        agent("new", bucket: .attention, updated: 40), agent("bad", bucket: .failed, updated: 30), agent("pin", bucket: .running, updated: 5),
    ]
    #expect(ListOptions().grouping == .live)
    let sections = ListArrangement.sections(agents, pinnedAt: ["w-pin": 1], options: ListOptions())
    // Needs-input counts as live; failed and unread are finished. Pinned leaves both.
    #expect(layout(sections) == ["pinned=pin", "live=ask,run", "finished=done,new,bad"])
    #expect(sections.map(\.kind) == [.pinned, .live, .finished])
}

@Test func liveGroupingLeavesOutEmptySections() {
    let finishedOnly = [agent("a", updated: 1), agent("b", bucket: .failed, updated: 2)]
    #expect(layout(ListArrangement.sections(finishedOnly, pinnedAt: [:], options: ListOptions())) == ["finished=b,a"])
    let liveOnly = [agent("a", bucket: .running, updated: 1)]
    #expect(layout(ListArrangement.sections(liveOnly, pinnedAt: [:], options: ListOptions())) == ["live=a"])
    // Filtering to running leaves just the live section.
    let mixed = finishedOnly + liveOnly
    #expect(layout(ListArrangement.sections(mixed, pinnedAt: [:], options: ListOptions(filter: .running))) == ["live=a"])
}

@Test func liveGroupingFollowsTheChosenSort() {
    let agents = [
        agent("x", bucket: .running, updated: 1, created: 5, title: "b"), agent("y", bucket: .running, updated: 2, created: 9, title: "a"),
        agent("z", updated: 3, created: 1, title: "c"),
    ]
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(sort: .name))) == ["live=y,x", "finished=z"])
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(sort: .created))) == ["live=y,x", "finished=z"])
}

@Test func headerTitlesNameOnlyWhatNeedsNaming() {
    func titles(_ agents: [AgentSummary], pinned: [String: Double] = [:], grouping: ListOptions.Grouping = .live) -> [String?] {
        let sections = ListArrangement.sections(agents, pinnedAt: pinned, options: ListOptions(grouping: grouping))
        return sections.indices.map { ListArrangement.headerTitle(at: $0, in: sections) }
    }
    let live = agent("l", bucket: .running, updated: 2), done = agent("d", updated: 1)
    #expect(titles([live, done]) == ["进行中", "已完成"])
    // Alone, the finished section needs no name; under only a pinned section it is "最近".
    #expect(titles([done]) == [nil])
    #expect(titles([done, agent("p", updated: 3)], pinned: ["w-p": 1]) == ["置顶", "最近"])
    #expect(titles([live, done], pinned: ["w-d": 1]) == ["置顶", "进行中"])
    #expect(titles([done, agent("p", updated: 3)], pinned: ["w-p": 1], grouping: .none) == ["置顶", "最近"])
    #expect(titles([done], grouping: .none) == [nil])
    #expect(titles([done], grouping: .project) == ["P1"])
}

@Test func hiddenAgentsAndProjectsAreLeftOut() {
    let agents = [agent("a", project: "p1", updated: 1), agent("b", project: "p2", updated: 2), agent("c", project: "p2", updated: 3)]
    var options = ListOptions(grouping: .none)
    options.hiddenAgents = ["c"]
    options.hiddenProjects = ["p1"]
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: options)) == ["all=b"])
}

@Test func statusGroupingAndSortPutUrgentFirst() {
    let agents = [
        agent("done", updated: 50), agent("run", bucket: .running, updated: 10),
        agent("ask", bucket: .needsInput, updated: 1), agent("new", bucket: .attention, updated: 20),
    ]
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .status)))
        == ["status:needs_input=ask", "status:running=run", "status:attention=new", "status:done=done"])
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, sort: .status)))
        == ["all=ask,run,new,done"])
}

@Test func filtersAndSearch() {
    let agents = [
        agent("a", bucket: .attention, updated: 3, title: "修复登录"), agent("b", bucket: .running, updated: 2, title: "写文档"),
        agent("c", updated: 1, title: "Deploy", labels: ["area": "ui"]),
    ]
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, filter: .unread))) == ["all=a"])
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, filter: .running))) == ["all=b"])
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, query: "登录"))) == ["all=a"])
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, query: "area: UI"))) == ["all=c"])
}

@Test func providerFilterKeepsOneProvidersConversations() {
    var other = agent("b", updated: 2)
    other.provider = "codex"
    let agents = [agent("a", updated: 1), other]
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, provider: "codex"))) == ["all=b"])
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, provider: "claude"))) == ["all=a"])
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none))) == ["all=b,a"])
}

@Test func sortByNameAndCreated() {
    let agents = [agent("x", updated: 1, created: 5, title: "b"), agent("y", updated: 2, created: 9, title: "a"), agent("z", updated: 3, created: 1, title: "c")]
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, sort: .name))) == ["all=y,x,z"])
    #expect(layout(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, sort: .created))) == ["all=y,x,z"])
}

@Test func archivedFilterHasNoPinnedSection() {
    let agents = [agent("a", updated: 1)]
    #expect(layout(ListArrangement.sections(agents, pinnedAt: ["w-a": 1], options: ListOptions(grouping: .none, filter: .archived))) == ["all=a"])
}

@Test func displayTitleIsThePaseoTitle() {
    var summary = agent("a", updated: 1, title: "https://github.com/cv-cat/")
    summary.workspaceName = "评估推荐个人仓库"
    #expect(summary.displayTitle == "评估推荐个人仓库")
    #expect(summary.preview == "github.com/cv-cat")
    // Without a workspace title, the agent's title stands in, and is not repeated as the preview.
    summary.workspaceName = nil
    #expect(summary.displayTitle == "github.com/cv-cat")
    #expect(summary.preview == nil)
    summary.title = "  修复登录\n然后补测试  "
    #expect(summary.displayTitle == "修复登录")
    summary.title = nil
    #expect(summary.displayTitle == "未命名会话")
}

@Test func compactTitleShortensOnlyBareURLs() {
    #expect(TitleText.compact("https://www.x.com/sino_go_global/status/2113") == "x.com/sino_go_global/status/2113")
    #expect(TitleText.compact("http://192.168.1.20:6767/") == "192.168.1.20")
    #expect(TitleText.compact("看看 https://github.com/a") == "看看 https://github.com/a")
    #expect(TitleText.compact("ftp://host/file") == "ftp://host/file")
}

@Test func leadingEmojiSplitsOff() {
    #expect(TitleText.leadingEmoji("💳 账单导出核对") == ("💳", "账单导出核对"))
    #expect(TitleText.leadingEmoji("🖥️ 重装开发机") == ("🖥️", "重装开发机"))
    #expect(TitleText.leadingEmoji("🤖客户端测试") == ("🤖", "客户端测试"))
    #expect(TitleText.leadingEmoji("重构 设置 页面") == (nil, "重构 设置 页面"))
    #expect(TitleText.leadingEmoji("1 号任务") == (nil, "1 号任务"))
    #expect(TitleText.leadingEmoji("©️ 版权") == ("©️", "版权"))
    #expect(TitleText.leadingEmoji("🔥") == (nil, "🔥"))
}

@Test func rowTitlesKeepTheirEmojiInlineWithOneSpace() {
    // Rows show the emoji as the title's first glyph; there is no separate column any more.
    #expect(TitleText.inlineEmoji("🤖客户端测试") == "🤖 客户端测试")
    #expect(TitleText.inlineEmoji("🖥️   重装开发机") == "🖥️ 重装开发机")
    #expect(TitleText.inlineEmoji("💳\u{3000}账单导出核对") == "💳 账单导出核对")
    #expect(TitleText.inlineEmoji("重构 设置 页面") == "重构 设置 页面")
    #expect(TitleText.inlineEmoji("🔥") == "🔥")
}
