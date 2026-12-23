// Adapted from monocode/mobile/src/features/sessions/LiveSessions.tsx and
// monocode/mobile/src/features/sessions/FinishedSessions.tsx (MIT, Copyright (c) 2026 Nick).
import Foundation

/// How the conversation list is grouped, sorted and filtered.
public struct ListOptions: Equatable, Sendable {
    public enum Grouping: String, CaseIterable, Sendable {
        /// Monocode's split: what is working or waiting for the user, then everything finished.
        case live, project, status, none
    }

    public enum Sort: String, CaseIterable, Sendable {
        case activity, created, name, status
    }

    public enum Filter: String, CaseIterable, Sendable {
        case all, running, needsInput, unread, archived
    }

    public var grouping: Grouping
    public var sort: Sort
    public var filter: Filter
    public var query: String
    /// Only one provider's conversations (Monocode's per-agent filter), by Paseo provider id.
    public var provider: String?
    /// Only one host's conversations (the official sidebar's host filter).
    public var host: UUID?
    /// `AgentSummary.key` / `scopedProjectKey` values hidden on this device (each host's own list).
    public var hiddenAgents: Set<String>
    public var hiddenProjects: Set<String>
    /// Names of the hosts shown together; with more than one, project sections say which host.
    public var hostNames: [UUID: String]
    /// Only one project's conversations (the list's project scope), by `AgentSummary.scopedProjectKey`.
    public var project: String?

    public init(grouping: Grouping = .live, sort: Sort = .activity, filter: Filter = .all, query: String = "",
                provider: String? = nil, host: UUID? = nil, hiddenAgents: Set<String> = [], hiddenProjects: Set<String> = [],
                hostNames: [UUID: String] = [:], project: String? = nil) {
        self.grouping = grouping
        self.sort = sort
        self.filter = filter
        self.query = query
        self.provider = provider
        self.host = host
        self.hiddenAgents = hiddenAgents
        self.hiddenProjects = hiddenProjects
        self.hostNames = hostNames
        self.project = project
    }
}

public struct ListSection: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case pinned
        case project(key: String)
        case projectLoose
        case folder(AgentFolderGroup)
        case status(StatusBucket)
        /// Running or waiting for the user (`.live` grouping).
        case live
        /// Everything else (`.live` grouping).
        case finished
        case all
        case externalChildren
    }

    public var id: String
    public var kind: Kind
    public var title: String
    public var agents: [AgentSummary]
    public var parentSectionID: String? = nil
    /// Project headers can precede folder sections and therefore have no rows of their own.
    public var projectAnchor: AgentSummary? = nil
    public var projectRowCount: Int? = nil

    package static let externalChildrenID = "external-children"
}

package struct ListRenderSection: Identifiable {
    package enum Header: Equatable { case none, row, section }

    package let section: ListSection
    package let title: String?
    package let header: Header
    package let isCollapsed: Bool
    package let agents: ArraySlice<AgentSummary>
    package var id: String { section.id }
}

public enum ListArrangement {
    /// Pinned conversations (their workspace is pinned) come first and leave their usual
    /// section. Every section, pinned included, follows the chosen sort, so times read in
    /// order. The archived filter has no pinned section. Agents from several hosts merge into
    /// one list; `pinnedAt` is keyed by `AgentSummary.pinKey` (the host-scoped workspace id).
    /// Sub-agents and workspace members fold into the holding row when the plain list is shown.
    public static func sections(_ agents: some Collection<AgentSummary>, pinnedAt: [String: Double], options: ListOptions,
                                folderSource: [AgentSummary]? = nil, serverIDs: [UUID: String] = [:]) -> [ListSection] {
        let showsFolders = options.grouping != .status || options.project != nil
        let folders = showsFolders ? AgentFolderGroup.resolve(folderSource ?? Array(agents)) : [:]
        return arrange(agents, pinnedAt: pinnedAt, options: options, folders: folders,
                       family: family(agents, options: options, serverIDs: serverIDs))
    }

    static func arrange(_ agents: some Collection<AgentSummary>, pinnedAt: [String: Double], options: ListOptions,
                        folders: [AgentFolderKey: AgentFolderGroup], family: SubAgentFamily) -> [ListSection] {
        let query = options.query.trimmingCharacters(in: .whitespaces)
        let folding = folds(options)
        var visible: [AgentSummary] = []
        var external: [AgentSummary] = []
        for agent in agents where isListed(agent, options) && matches(agent, options.filter) {
            if folding {
                switch family.placement(of: agent, isInScope: { isListed($0, options) }) {
                case .main: visible.append(agent)
                case .external: external.append(agent)
                case .folded: break
                }
            } else if query.isEmpty || matches(agent, query: query, family: family) {
                visible.append(agent)
            }
        }
        let activity: (AgentSummary) -> Double = { folding ? family.updatedAt(of: $0) : $0.updatedAt }
        let bucket: (AgentSummary) -> StatusBucket = { agent in
            guard folding, let rollup = family.rollup(of: agent) else { return agent.bucket }
            if rollup.needsInput > 0 { return .needsInput }
            if rollup.running > 0 && (agent.bucket == .done || agent.bucket == .attention) { return .running }
            return agent.bucket
        }
        var sections: [ListSection] = []
        let sort = comparator(options.sort, activity: activity, bucket: bucket, title: family.title)
        let sorted = visible.sorted(by: sort)
        let isPinned = { (agent: AgentSummary) in
            options.filter != .archived && agent.pinKey.map { pinnedAt[$0] != nil } == true
        }
        let pinned = sorted.filter(isPinned)
        if !pinned.isEmpty {
            sections.append(ListSection(id: "pinned", kind: .pinned, title: "置顶", agents: pinned))
        }
        var ordered = sorted.filter { !isPinned($0) }
        let showsFolders = options.grouping != .status || options.project != nil

        func folderSections(_ candidates: [AgentSummary], parent: String? = nil) -> [ListSection] {
            var keys: [AgentFolderKey] = []
            var rows: [AgentFolderKey: [AgentSummary]] = [:]
            for agent in candidates {
                guard let key = agent.folderKey, folders[key] != nil else { continue }
                if rows[key] == nil {
                    keys.append(key)
                    rows[key] = []
                }
                if !isPinned(agent) { rows[key]?.append(agent) }
            }
            return keys.compactMap { key in
                guard let folder = folders[key], let members = rows[key] else { return nil }
                return ListSection(id: key.id, kind: .folder(folder), title: folder.folder.name, agents: members, parentSectionID: parent)
            }
        }

        if options.grouping != .project && showsFolders {
            sections += folderSections(sorted)
            ordered.removeAll { $0.folderKey.flatMap { folders[$0] } != nil }
        }
        switch options.grouping {
        case .none:
            if !ordered.isEmpty { sections.append(ListSection(id: "all", kind: .all, title: "全部", agents: ordered)) }
        case .live:
            let isLive = { bucket($0) == .running || bucket($0) == .needsInput }
            let live = ordered.filter(isLive)
            let finished = ordered.filter { !isLive($0) }
            if !live.isEmpty { sections.append(ListSection(id: "live", kind: .live, title: "进行中", agents: live)) }
            if !finished.isEmpty { sections.append(ListSection(id: "finished", kind: .finished, title: "已完成", agents: finished)) }
        case .status:
            let groups = Dictionary(grouping: ordered, by: bucket)
            for bucket in statusOrder {
                if let members = groups[bucket] {
                    sections.append(ListSection(id: "status:\(bucket.rawValue)", kind: .status(bucket), title: title(for: bucket), agents: members))
                }
            }
        case .project:
            // `ordered` is already sorted, so each group keeps the order and its first member leads.
            var seenProjects: Set<String> = []
            let pinnedWithFolders = pinned.filter { $0.folderKey.flatMap { folders[$0] } != nil }
            var keys = (ordered + pinnedWithFolders).map(\.scopedProjectKey).filter { seenProjects.insert($0).inserted }
            let groups = Dictionary(grouping: sorted.filter { !isPinned($0) || $0.folderKey.flatMap { folders[$0] } != nil },
                                    by: \.scopedProjectKey)
            if options.sort == .name {
                keys.sort { lhs, rhs in
                    let comparison = groups[lhs]![0].projectName.localizedStandardCompare(groups[rhs]![0].projectName)
                    return comparison == .orderedSame ? lhs < rhs : comparison == .orderedAscending
                }
            }
            for key in keys {
                let members = groups[key]!
                let host = options.hostNames.count > 1 ? members[0].hostID.flatMap { options.hostNames[$0] } : nil
                let title = host.map { "\(members[0].projectName) · \($0)" } ?? members[0].projectName
                let id = "project:\(key)"
                let blocks = folderSections(members, parent: id)
                let loose = members.filter { !isPinned($0) && $0.folderKey.flatMap { folders[$0] } == nil }
                if blocks.isEmpty {
                    sections.append(ListSection(id: id, kind: .project(key: key), title: title, agents: loose))
                } else {
                    sections.append(ListSection(id: id, kind: .project(key: key), title: title, agents: [],
                                                projectAnchor: members[0], projectRowCount: members.filter { !isPinned($0) }.count))
                    sections += blocks
                    if !loose.isEmpty {
                        sections.append(ListSection(id: "project-loose:\(key)", kind: .projectLoose, title: "", agents: loose, parentSectionID: id))
                    }
                }
            }
        }
        if !external.isEmpty {
            sections.append(ListSection(id: ListSection.externalChildrenID, kind: .externalChildren,
                                        title: "外部子任务", agents: external.sorted(by: sort)))
        }
        return sections
    }

    public static func family(_ agents: some Collection<AgentSummary>, options: ListOptions,
                              serverIDs: [UUID: String] = [:]) -> SubAgentFamily {
        SubAgentFamily(agents.filter { !options.hiddenAgents.contains($0.key) && !options.hiddenProjects.contains($0.scopedProjectKey) },
                       foldsWorkspaces: true, respectsFolders: true, serverIDs: serverIDs)
    }

    static func folds(_ options: ListOptions) -> Bool {
        options.filter == .all && options.query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Not hidden on this device, and on the chosen host, provider and project.
    static func isListed(_ agent: AgentSummary, _ options: ListOptions) -> Bool {
        !options.hiddenAgents.contains(agent.key)
            && !options.hiddenProjects.contains(agent.scopedProjectKey)
            && (options.host == nil || agent.hostID == options.host)
            && (options.provider == nil || agent.provider == options.provider)
            && (options.project == nil || agent.scopedProjectKey == options.project)
    }

    /// Working now or waiting for the user: Monocode's "live" sessions.
    public static func isLive(_ agent: AgentSummary) -> Bool {
        agent.bucket == .running || agent.bucket == .needsInput
    }

    /// The header a section shows, or nil for none. Project and status sections are named. An
    /// ungrouped rest, or the finished section with nothing live above it, is "最近" under a
    /// pinned section and unnamed when first; finished under a live section is "已完成".
    public static func headerTitle(at index: Int, in sections: [ListSection]) -> String? {
        let section = sections[index]
        switch section.kind {
        case .all:
            return index > 0 ? "最近" : nil
        case .finished:
            if sections[..<index].contains(where: { $0.kind == .live }) { return section.title }
            return index > 0 ? "最近" : nil
        case .projectLoose: return nil
        case .pinned, .project, .folder, .status, .live, .externalChildren:
            return section.title
        }
    }

    /// Translate logical sections into list rows and native sections. A title with no visible
    /// members is a regular control row, so the plain list never pins an empty section.
    package static func renderPlan(_ sections: [ListSection], collapsed: Set<String>,
                                   collapsedFolders: [UUID: Set<String>], pinnedLimit: Int?,
                                   showsExternalChildren: Bool = false) -> [ListRenderSection] {
        sections.enumerated().compactMap { index, section in
            if let parent = section.parentSectionID, collapsed.contains(parent) { return nil }
            let isCollapsed: Bool
            if case .folder(let group) = section.kind {
                isCollapsed = group.key.hostID.flatMap { collapsedFolders[$0]?.contains(section.id) } ?? false
            } else if section.kind == .externalChildren {
                isCollapsed = !showsExternalChildren
            } else {
                isCollapsed = collapsed.contains(section.id)
            }
            let title = headerTitle(at: index, in: sections)
            let agents = isCollapsed ? section.agents.prefix(0) :
                section.agents.prefix(section.kind == .pinned ? pinnedLimit ?? section.agents.count : section.agents.count)
            guard !agents.isEmpty || title != nil else { return nil }
            let placement: ListRenderSection.Header = title == nil ? .none : (agents.isEmpty ? .row : .section)
            return ListRenderSection(section: section, title: title, header: placement, isCollapsed: isCollapsed, agents: agents)
        }
    }

    /// Most urgent first, the order of the official app's status view.
    public static let statusOrder: [StatusBucket] = [.needsInput, .failed, .running, .attention, .done]

    public static func title(for bucket: StatusBucket) -> String {
        switch bucket {
        case .needsInput: "需要处理"
        case .failed: "出错"
        case .running: "运行中"
        case .attention: "未读"
        case .done: "已完成"
        }
    }

    private static func matches(_ agent: AgentSummary, _ filter: ListOptions.Filter) -> Bool {
        switch filter {
        case .all, .archived: true
        case .running: agent.bucket == .running
        case .needsInput: agent.bucket == .needsInput
        case .unread: agent.isUnread
        }
    }

    private static func matches(_ agent: AgentSummary, query: String, family: SubAgentFamily) -> Bool {
        let fields = [agent.title, family.title(of: agent), agent.projectName, agent.branch, agent.provider]
            .compactMap { $0 } + agent.labelTexts
        return fields.contains { $0.localizedStandardContains(query) }
    }

    /// Holds the list still while a row's dialog is open: every row stays in the section and place
    /// it had in `held` (so a running row that finishes doesn't jump to 已完成 under its popover),
    /// with its data from `fresh`. Rows that left disappear; rows that arrived go after the held
    /// ones, in their own section.
    public static func holding(_ fresh: [ListSection], in held: [ListSection]) -> [ListSection] {
        var latest: [String: AgentSummary] = [:]
        for section in fresh { for agent in section.agents { latest[agent.key] = agent } }
        let external = fresh.last.flatMap { $0.kind == .externalChildren ? $0 : nil }
        let externalKeys = Set(external?.agents.map(\.key) ?? [])
        let latestSections = Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, $0) })
        let kept = held.filter { $0.kind != .externalChildren }.map { section in
            var kept = latestSections[section.id] ?? section
            kept.agents = section.agents.compactMap { externalKeys.contains($0.key) ? nil : latest[$0.key] }
            // The project may have become a loose-only section in fresh while a held dialog
            // still anchors its rows under the old folder. Keep the project's control reachable.
            if let anchor = section.projectAnchor, kept.projectAnchor == nil {
                kept.projectAnchor = anchor
                kept.projectRowCount = latestSections[section.id]?.agents.count ?? section.projectRowCount
            }
            return kept
        }
        let heldKeys = Set(kept.flatMap { $0.agents.map(\.key) })
        let parents = Set(kept.filter { !$0.agents.isEmpty }.compactMap(\.parentSectionID))
        var result = kept.filter { section in
            !section.agents.isEmpty || latestSections[section.id]?.agents.isEmpty == true || parents.contains(section.id)
        }
        var indices = Dictionary(uniqueKeysWithValues: result.enumerated().map { ($1.id, $0) })
        for section in fresh where section.kind != .externalChildren {
            let arrived = section.agents.filter { !heldKeys.contains($0.key) }
            if let index = indices[section.id] {
                result[index].agents += arrived
            } else if !arrived.isEmpty || section.agents.isEmpty {
                var added = section
                added.agents = arrived
                indices[section.id] = result.count
                result.append(added)
            }
        }
        if let external { result.append(external) }
        return result
    }

    private static func comparator(_ sort: ListOptions.Sort, activity: @escaping (AgentSummary) -> Double,
                                   bucket: @escaping (AgentSummary) -> StatusBucket,
                                   title: @escaping (AgentSummary) -> String) -> (AgentSummary, AgentSummary) -> Bool {
        let byActivity: (AgentSummary, AgentSummary) -> Bool = { lhs, rhs in
            let left = activity(lhs), right = activity(rhs)
            return left == right ? lhs.key < rhs.key : left > right
        }
        switch sort {
        case .activity:
            return byActivity
        case .created:
            return { lhs, rhs in lhs.createdAt == rhs.createdAt ? lhs.key < rhs.key : lhs.createdAt > rhs.createdAt }
        case .name:
            return { lhs, rhs in
                let comparison = title(lhs).localizedStandardCompare(title(rhs))
                return comparison == .orderedSame ? lhs.key < rhs.key : comparison == .orderedAscending
            }
        case .status:
            let rank = Dictionary(uniqueKeysWithValues: statusOrder.enumerated().map { ($1, $0) })
            return { lhs, rhs in
                let left = bucket(lhs), right = bucket(rhs)
                return left == right ? byActivity(lhs, rhs) : rank[left]! < rank[right]!
            }
        }
    }
}
