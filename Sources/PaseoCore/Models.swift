import Foundation

/// Status buckets as derived by the SDK's `deriveAgentStateBucket`.
public enum StatusBucket: String, Codable, Sendable, CaseIterable {
    /// A permission is pending — the only case that needs the user.
    case needsInput = "needs_input"
    case failed
    case running
    /// Finished and not yet looked at.
    case attention
    case done
}

public struct PermissionAction: Codable, Hashable, Sendable, Identifiable {
    public enum Behavior: String, Codable, Sendable { case allow, deny }
    public var id: String
    public var label: String
    public var behavior: Behavior
    /// The daemon's "primary" / "secondary" / "danger" styling hint.
    public var variant: String?
    /// "implement", "implement_resume" or "dismiss" on plan approvals.
    public var intent: String?

    public init(id: String, label: String, behavior: Behavior, variant: String? = nil, intent: String? = nil) {
        self.id = id
        self.label = label
        self.behavior = behavior
        self.variant = variant
        self.intent = intent
    }
}

/// One question of a "question" permission (Claude's AskUserQuestion and its equivalents).
public struct PermissionQuestion: Codable, Hashable, Sendable {
    public struct Option: Codable, Hashable, Sendable {
        public var label: String
        public var description: String?

        public init(label: String, description: String? = nil) {
            self.label = label
            self.description = description
        }
    }

    public var header: String
    public var question: String
    public var options: [Option]
    public var multiSelect: Bool
    /// The question takes a free-text answer, alongside its options.
    public var allowOther: Bool
    /// An empty answer is acceptable.
    public var allowEmpty: Bool
    public var placeholder: String?
    /// Replaces "跳过" on the dismiss button.
    public var dismissLabel: String?

    public init(header: String, question: String, options: [Option] = [], multiSelect: Bool = false, allowOther: Bool = false,
                allowEmpty: Bool = false, placeholder: String? = nil, dismissLabel: String? = nil) {
        self.header = header
        self.question = question
        self.options = options
        self.multiSelect = multiSelect
        self.allowOther = allowOther
        self.allowEmpty = allowEmpty
        self.placeholder = placeholder
        self.dismissLabel = dismissLabel
    }
}

public struct PermissionRequest: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// "tool", "plan", "question", "mode" or "other".
    public var kind: String
    public var title: String
    public var description: String?
    public var actions: [PermissionAction]
    /// The tool's name, e.g. "Write".
    public var name: String?
    /// The tool input as pretty-printed JSON (clipped); nil for questions and plans.
    public var inputText: String?
    /// The proposed plan, for plan approvals.
    public var planText: String?
    /// The parsed questions of a "question" request.
    public var questions: [PermissionQuestion]?
    /// The provider offered allow rules that make "allow" stick for the session.
    public var canAllowForSession: Bool?
    /// Those rules, e.g. "Bash(npm test:*)", shown on the card so the user sees what they grant.
    public var sessionRule: String?

    public init(id: String, kind: String, title: String, description: String? = nil, actions: [PermissionAction] = [], name: String? = nil,
                inputText: String? = nil, planText: String? = nil, questions: [PermissionQuestion]? = nil, canAllowForSession: Bool? = nil,
                sessionRule: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.description = description
        self.actions = actions
        self.name = name
        self.inputText = inputText
        self.planText = planText
        self.questions = questions
        self.canAllowForSession = canAllowForSession
        self.sessionRule = sessionRule
    }
}

/// One button of an approval card, with the response it sends.
public struct PermissionChoice: Identifiable, Equatable, Sendable {
    public enum Style: Sendable { case deny, session, once, primary, secondary }

    public var id: String
    public var title: String
    public var style: Style
    public var response: PermissionResponse

    public init(id: String, title: String, style: Style, response: PermissionResponse) {
        self.id = id
        self.title = title
        self.style = style
        self.response = response
    }
}

extension PermissionRequest {
    /// The buttons for a tool, plan or mode request, following the official app
    /// (`PermissionRequestCard` in packages/app/src/agent-stream/view.tsx): the request's own actions
    /// when the daemon sent any, else reject / accept (ids "reject" and "accept"), plus
    /// "本次会话允许" when the provider suggested permission updates. Questions have their own form.
    public var choices: [PermissionChoice] {
        if kind == "question" { return [] }
        if !actions.isEmpty {
            return actions.map { action in
                PermissionChoice(
                    id: action.id,
                    title: Self.localized(action),
                    style: Self.style(of: action),
                    response: PermissionResponse(behavior: action.behavior, actionId: action.id))
            }
        }
        var result = [PermissionChoice(id: "reject", title: "拒绝", style: .deny, response: PermissionResponse(behavior: .deny, actionId: "reject"))]
        if canAllowForSession == true, kind != "plan" {
            result.append(PermissionChoice(
                id: "accept-session", title: "本次会话允许", style: .session,
                response: PermissionResponse(behavior: .allow, actionId: "accept", forSession: true)))
        }
        result.append(PermissionChoice(
            id: "accept", title: kind == "plan" ? "执行方案" : "允许一次", style: kind == "plan" ? .primary : .once,
            response: PermissionResponse(behavior: .allow, actionId: "accept")))
        return result
    }

    private static func style(of action: PermissionAction) -> PermissionChoice.Style {
        if action.behavior == .deny { return .deny }
        if action.intent == "implement" || action.variant == "primary" { return .primary }
        if ["once", "accept", "allow"].contains(action.id) { return .once }
        return .secondary
    }

    /// Chinese titles for the daemon's well-known actions; anything else keeps the provider's label.
    private static func localized(_ action: PermissionAction) -> String {
        switch action.id {
        case "reject", "deny": return "拒绝"
        case "accept", "once", "allow": return "允许一次"
        case "always": return "始终允许"
        case "implement": return "执行方案"
        default:
            if action.intent == "implement_resume", action.label.hasPrefix("Implement with ") {
                return "以 \(action.label.dropFirst("Implement with ".count)) 执行"
            }
            return action.label
        }
    }
}

/// A question card's answers, built the way the official app does
/// (packages/app/src/components/question-form-card-core.ts).
public struct QuestionForm: Equatable, Sendable {
    public let questions: [PermissionQuestion]
    public private(set) var selections: [Int: Set<Int>] = [:]
    public private(set) var otherTexts: [Int: String] = [:]

    public init(_ questions: [PermissionQuestion]) {
        self.questions = questions
    }

    /// Questions with no options, or that allow another answer, take typed text.
    public func showsTextInput(_ question: Int) -> Bool {
        questions[question].options.isEmpty || questions[question].allowOther
    }

    public func isSelected(_ option: Int, in question: Int) -> Bool {
        selections[question]?.contains(option) ?? false
    }

    /// Single-select: an option and a typed answer replace each other. Multi-select keeps both.
    public mutating func toggle(_ option: Int, in question: Int) {
        var current = selections[question] ?? []
        if questions[question].multiSelect {
            if current.contains(option) { current.remove(option) } else { current.insert(option) }
        } else if current.contains(option) {
            current = []
        } else {
            current = [option]
            otherTexts[question] = nil
        }
        selections[question] = current
    }

    /// Opening the typed answer of a single-select question lets go of the chosen option.
    public mutating func clearSelection(_ question: Int) {
        selections[question] = []
    }

    public mutating func setOther(_ text: String, for question: Int) {
        otherTexts[question] = text
        if !questions[question].multiSelect, !text.isEmpty { selections[question] = [] }
    }

    public func otherText(for question: Int) -> String { otherTexts[question] ?? "" }

    public func isAnswered(_ question: Int) -> Bool {
        if let selected = selections[question], !selected.isEmpty { return true }
        guard showsTextInput(question) else { return false }
        if !otherText(for: question).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return questions[question].allowEmpty
    }

    public var isComplete: Bool { questions.indices.allSatisfy(isAnswered) }

    /// Answers keyed by question header, as `updatedInput.answers`.
    public func answers() -> [String: String] {
        var answers: [String: String] = [:]
        for (index, question) in questions.enumerated() {
            let labels = (selections[index] ?? []).sorted().map { question.options[$0].label }
            let other = otherText(for: index).trimmingCharacters(in: .whitespacesAndNewlines)
            if showsTextInput(index) {
                if !other.isEmpty {
                    // Multi-select keeps the checked options and appends the typed one.
                    answers[question.header] = question.multiSelect ? (labels + [other]).joined(separator: ", ") : other
                    continue
                }
                if question.allowEmpty, question.options.isEmpty {
                    answers[question.header] = ""
                    continue
                }
            }
            if !labels.isEmpty { answers[question.header] = labels.joined(separator: ", ") }
        }
        return answers
    }

    /// Skipping submits empty answers when every question is optional and free-text; otherwise it denies.
    public var submitsEmptyOnDismiss: Bool {
        !questions.isEmpty && questions.allSatisfy { $0.allowEmpty && $0.options.isEmpty }
    }

    public var dismissLabel: String {
        questions.compactMap(\.dismissLabel).first ?? "跳过"
    }

    public var submission: PermissionResponse {
        PermissionResponse(behavior: .allow, answers: answers())
    }

    /// What 跳过 sends.
    public var dismissal: PermissionResponse {
        submitsEmptyOnDismiss ? submission : PermissionResponse(behavior: .deny, message: "Dismissed by user")
    }
}

public struct AgentSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String?
    public var provider: String
    public var model: String?
    public var cwd: String
    public var projectKey: String
    public var projectName: String
    public var workspaceName: String?
    public var status: String
    public var bucket: StatusBucket
    /// Milliseconds since 1970, as JavaScript timestamps.
    public var createdAt: Double
    public var updatedAt: Double
    public var lastUserMessageAt: Double?
    public var lastError: String?
    public var archivedAt: Double?
    public var workspaceId: String?
    public var branch: String?
    /// The user's tags; Paseo's own `paseo.*` bookkeeping labels are left out.
    public var labels: [String: String]
    /// The agent that started this one, qualified by `parentServerId` when present.
    public var parentAgentId: String?
    /// "finished", "error" or "permission" while the agent wants the user's attention.
    public var attentionReason: String?
    public var modeId: String?
    public var modes: [AgentMode]
    public var thinkingOptionId: String?
    public var contextUsedTokens: Double?
    public var contextMaxTokens: Double?
    public var pendingPermissions: [PermissionRequest]
    /// The host this conversation lives on, stamped by its HostSession (never sent by the daemon).
    public var hostID: UUID?
    /// `paseo.parent-server-id`: the parent's daemon when it named one (absent means this host).
    public var parentServerId: String? = nil
    /// What the provider can rewind: "conversation", "files", "both" (empty or nil: no rewind).
    public var rewindModes: [String]? = nil

    @DecodedAgentFolder public var folder: AgentFolder? = nil
    public var folderProject: AgentFolderProject? = nil

    /// Opening, sending and every action go to this conversation's own host.
    public var ref: AgentRef? { hostID.map { AgentRef(hostID: $0, agentId: id) } }

    /// Unique across hosts: the list's row identity and hidden-list key.
    public var key: String { HostScope.key(id, on: hostID) }

    /// Project paths and workspace ids are per daemon; two Macs may share them.
    public var scopedProjectKey: String { HostScope.key(projectKey, on: hostID) }
    public var pinKey: String? { workspaceId.map { HostScope.key($0, on: hostID) } }

    /// The Paseo title, as the official app shows it: the workspace's name (its generated or
    /// user-set title), else the agent's own title, which is usually its first prompt.
    public var displayTitle: String {
        if !isSubAgent, let name = workspaceName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return TitleText.compact(name)
        }
        return ownTitle
    }

    var ownTitle: String {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return "未命名会话" }
        return TitleText.compact(title)
    }

    /// One line of what the conversation is about (the agent's title / first prompt),
    /// or nil when that is already the display title.
    public var preview: String? {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        let line = TitleText.compact(title)
        return line == displayTitle ? nil : line
    }
    public var updatedDate: Date { Date(timeIntervalSince1970: updatedAt / 1000) }
    public var isArchived: Bool { archivedAt != nil }
    public var isSubAgent: Bool { parentAgentId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
    public var isRunning: Bool { status == "running" }
    /// Finished or failed since the user last looked.
    public var isUnread: Bool { bucket == .attention || attentionReason == "finished" || attentionReason == "error" }
    public var modeLabel: String? { modes.first { $0.id == modeId }?.label ?? modeId }

    /// Tags as shown on chips: "urgent" for flag-style labels, "area: ui" otherwise.
    public var labelTexts: [String] {
        labels.sorted { $0.key < $1.key }.map { key, value in
            value.isEmpty || value == "true" ? key : "\(key): \(value)"
        }
    }
}

public struct AgentMode: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
}

public struct ToolInfo: Codable, Hashable, Sendable {
    public var name: String
    /// The daemon's tool detail type: shell, read, edit, write, search, fetch, sub_agent, plan, …
    public var kind: String
    public var status: String
    public var summary: String
    public var detail: String
    /// The file a read/edit/write touched, for counting distinct files.
    public var path: String?

    public init(name: String, kind: String, status: String, summary: String, detail: String, path: String? = nil) {
        self.name = name
        self.kind = kind
        self.status = status
        self.summary = summary
        self.detail = detail
        self.path = path
    }
}

public struct TimelineRow: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case user, assistant, reasoning, tool, todo, error, notice
    }

    /// The row's first timeline seq; stable for the life of a timeline epoch.
    public var id: String
    public var seq: Int
    public var kind: Kind
    public var text: String
    public var time: Double
    public var tool: ToolInfo?
    /// The daemon's canonical turn id, when the timeline has one.
    public var turnId: String?
    /// User prompts: the id `agent.rewind.request` rewinds to.
    public var messageId: String?

    public init(id: String, seq: Int, kind: Kind, text: String, time: Double, tool: ToolInfo? = nil, turnId: String? = nil,
                messageId: String? = nil) {
        self.id = id
        self.seq = seq
        self.kind = kind
        self.text = text
        self.time = time
        self.tool = tool
        self.turnId = turnId
        self.messageId = messageId
    }
}

public struct ServerInfo: Codable, Equatable, Sendable {
    public var serverId: String?
    public var version: String?
    public var transport: String
    public var sdkVersion: String
    public var endpoint: String?
    public var deviceAuthenticated: Bool?
    /// The host supports `setWorkspacePinned` / `markWorkspaceUnread`.
    public var canPin: Bool
    public var canMarkUnread: Bool
    /// The daemon advertises `workspaceMultiplicity` (v0.1.97+): a new conversation may join an
    /// existing workspace or start in a worktree. Optional so older caches still decode.
    public var canWorkspaces: Bool?
    public var canStandalone: Bool?
    public var hasServerQueue: Bool?
    public var canEnqueue: Bool?
    public var canProviderChildren: Bool?
    private var folderSupport: Bool? = nil
    public var supportsFolders: Bool { folderSupport == true }
    var folderWriteAllowed: Bool? = nil
    /// How long this route took to connect (attempts and probes; nil once adopted).
    public var connectMs: Int?

    private enum CodingKeys: String, CodingKey {
        case serverId, version, transport, sdkVersion, endpoint, deviceAuthenticated
        case canPin, canMarkUnread, canWorkspaces, canStandalone, hasServerQueue, canEnqueue, canProviderChildren, connectMs
        case folderSupport = "supportsFolders"
        case folderWriteAllowed
    }
}

// MARK: - New conversation

public struct ProjectInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// Matches `AgentSummary.projectKey` when the daemon reports it.
    public var key: String?
    public var name: String
    public var path: String
    public var kind: String
}

/// A daemon launch profile ("Agent 配置"); `notes` is its 适用场景.
public struct LaunchProfile: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var provider: String
    public var model: String?
    public var modeId: String?
    public var thinkingOptionId: String?
    public var notes: String?
}

public struct LaunchOptions: Codable, Sendable {
    public var projects: [ProjectInfo]
    public var profiles: [LaunchProfile]
}

public struct ThinkingOption: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
}

public struct ModelInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var aliases: [String]? = nil
    public var isDefault: Bool
    public var defaultThinkingOptionId: String?
    public var thinkingOptions: [ThinkingOption]
}

public struct ProviderInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var baseProvider: String? = nil
    /// "ready", "loading", "error" or "unavailable".
    public var status: String
    public var enabled: Bool
    public var defaultModeId: String?
    public var modes: [AgentMode]
    public var models: [ModelInfo]

    public var isUsable: Bool { enabled && status == "ready" }
}

/// What a new conversation starts with.
public struct LaunchRequest: Codable, Hashable, Sendable {
    public var projectId: String?
    public var path: String?
    public var provider: String
    public var model: String?
    public var modeId: String?
    public var thinkingOptionId: String?
    public var prompt: String
    /// Where it starts; nil is the project directory (the request is then exactly as before).
    public var workspace: WorkspaceChoice?
    /// One per user send, reused when the same send is retried (see `SendIdentity`).
    public var idempotencyKey: String?
    public var images: [OutgoingImage]?

    public init(project: ProjectInfo?, provider: String, model: String?, modeId: String?, thinkingOptionId: String?,
                prompt: String, workspace: WorkspaceChoice? = nil, idempotencyKey: String? = nil,
                images: [OutgoingImage]? = nil) {
        projectId = project?.id
        path = project?.path
        self.provider = provider
        self.model = model
        self.modeId = modeId
        self.thinkingOptionId = thinkingOptionId
        self.prompt = prompt
        self.workspace = workspace
        self.idempotencyKey = idempotencyKey
        self.images = images?.isEmpty == true ? nil : images
    }
}

public struct OlderPage: Codable, Sendable {
    public var epoch: String
    public var rows: [TimelineRow]
    public var hasOlder: Bool
}

/// Coalesced pushes from the JS facade.
public enum BridgeEvent: Decodable, Sendable {
    case connection(status: String, error: String?, retrying: Bool = false)
    case serverInfo(ServerInfo)
    case agentDetail(AgentSummary)
    case archivePreview([AgentSummary])
    case agents(reset: Bool, upserts: [AgentSummary], removals: [String])
    case timeline(agentId: String, epoch: String, reset: Bool, rows: [TimelineRow], hasOlder: Bool?)
    case providerChildren(parentId: String, list: ProviderChildren)
    case providerChildChanged(parentId: String, childId: String?)
    case serverQueue(agentId: String, queue: ServerQueue)
    case timelineError(agentId: String, error: String)
    /// Pinned workspaces: workspaceId → pinnedAt (ms), nil for unpinned.
    case pins(reset: Bool, pins: [String: Double?])
    /// A workspace's title changed (renamed here, elsewhere, or generated by the daemon).
    case workspaceName(workspaceId: String, name: String)

    private enum Key: String, CodingKey {
        case type, status, error, retrying, reset, queue, info, agent, parentId, childId, children, loading, upserts, removals, agentId, epoch, rows, hasOlder, pins, workspaceId, name
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        switch try c.decode(String.self, forKey: .type) {
        case "connection":
            self = .connection(status: try c.decode(String.self, forKey: .status),
                               error: try c.decodeIfPresent(String.self, forKey: .error),
                               retrying: try c.decodeIfPresent(Bool.self, forKey: .retrying) ?? false)
        case "serverInfo":
            self = .serverInfo(try c.decode(ServerInfo.self, forKey: .info))
        case "agentDetail":
            self = .agentDetail(try c.decode(AgentSummary.self, forKey: .agent))
        case "archivePreview":
            self = .archivePreview(try c.decode([AgentSummary].self, forKey: .upserts))
        case "agents":
            self = .agents(reset: try c.decode(Bool.self, forKey: .reset),
                           upserts: try c.decode([AgentSummary].self, forKey: .upserts),
                           removals: try c.decode([String].self, forKey: .removals))
        case "timeline":
            self = .timeline(agentId: try c.decode(String.self, forKey: .agentId),
                             epoch: try c.decode(String.self, forKey: .epoch),
                             reset: try c.decode(Bool.self, forKey: .reset),
                             rows: try c.decode([TimelineRow].self, forKey: .rows),
                             hasOlder: try c.decodeIfPresent(Bool.self, forKey: .hasOlder))
        case "providerChildren":
            let parent = try c.decode(String.self, forKey: .parentId)
            let children = try c.decode([ProviderChild].self, forKey: .children)
            self = .providerChildren(parentId: parent, list: ProviderChildren(
                children: children.filter { $0.parentAgentId == parent }, loading: try c.decode(Bool.self, forKey: .loading),
                error: try c.decodeIfPresent(String.self, forKey: .error)
            ))
        case "providerChildChanged":
            self = .providerChildChanged(parentId: try c.decode(String.self, forKey: .parentId),
                                         childId: try c.decodeIfPresent(String.self, forKey: .childId))
        case "serverQueue":
            self = .serverQueue(agentId: try c.decode(String.self, forKey: .agentId),
                                queue: try c.decode(ServerQueue.self, forKey: .queue))
        case "timelineError":
            self = .timelineError(agentId: try c.decode(String.self, forKey: .agentId),
                                  error: try c.decode(String.self, forKey: .error))
        case "pins":
            self = .pins(reset: try c.decode(Bool.self, forKey: .reset),
                         pins: try c.decode([String: Double?].self, forKey: .pins))
        case "workspaceName":
            self = .workspaceName(workspaceId: try c.decode(String.self, forKey: .workspaceId),
                                  name: try c.decode(String.self, forKey: .name))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown event \(other)")
        }
    }
}

public enum BridgeError: LocalizedError, Sendable {
    case runtime(String)
    case remote(String)
    case authentication(String)
    case connectionTimeout(String)
    /// A daemon write refused because the session is read-only (DEBUG automation); names the call.
    case readOnly(action: String)

    public var errorDescription: String? {
        switch self {
        case .runtime(let message), .remote(let message), .authentication(let message), .connectionTimeout(let message): message
        case .readOnly: "只读模式：不会修改守护进程"
        }
    }

    /// Read-only refusals are expected in automated sessions: skipped silently, never alerted.
    public static func isReadOnly(_ error: Error) -> Bool {
        if case .readOnly? = error as? BridgeError { true } else { false }
    }
}
