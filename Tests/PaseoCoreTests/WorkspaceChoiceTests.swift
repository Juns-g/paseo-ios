import Foundation
import Testing
@testable import PaseoCore

private let project = ProjectInfo(id: "p1", key: "/repo", name: "repo", path: "/repo", kind: "git")

private func json(_ value: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

private func object(_ value: some Encodable) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: try JSONEncoder().encode(value)) as! [String: Any]
}

// MARK: - LaunchRequest

@Test func launchRequestWithoutAWorkspaceIsTheOldRequest() throws {
    let request = LaunchRequest(project: project, provider: "claude", model: "opus", modeId: nil,
                                thinkingOptionId: "high", prompt: "hi")
    // Exactly the keys the bridge got before workspace choice existed.
    #expect(try json(request) == #"{"model":"opus","path":"\/repo","projectId":"p1","prompt":"hi","provider":"claude","thinkingOptionId":"high"}"#)
    // An empty image list is no images at all.
    let noImages = LaunchRequest(project: project, provider: "claude", model: nil, modeId: nil,
                                 thinkingOptionId: nil, prompt: "hi", images: [])
    #expect(try object(noImages)["images"] == nil)
}

@Test func launchRequestEncodesEachWorkspaceMode() throws {
    func workspace(_ choice: WorkspaceChoice) throws -> [String: String] {
        let request = LaunchRequest(project: project, provider: "codex", model: nil, modeId: nil, thinkingOptionId: nil,
                                    prompt: "go", workspace: choice, idempotencyKey: "k1")
        let body = try object(request)
        #expect(body["idempotencyKey"] as? String == "k1")
        #expect(body["path"] as? String == "/repo")
        return body["workspace"] as! [String: String]
    }
    #expect(try workspace(.workspace(id: "w9")) == ["kind": "workspace", "workspaceId": "w9"])
    #expect(try workspace(.existingWorktree(path: "/repo/.paseo/wt")) == ["kind": "existingWorktree", "path": "/repo/.paseo/wt"])
    #expect(try workspace(.newWorktree(branchName: "feat/x", baseBranch: "main"))
        == ["kind": "newWorktree", "branchName": "feat/x", "baseBranch": "main"])
    // Both names are optional: the daemon picks.
    #expect(try workspace(.newWorktree(branchName: nil, baseBranch: nil)) == ["kind": "newWorktree"])
}

@Test func workspaceChoiceRoundTrips() throws {
    let choices: [WorkspaceChoice] = [.workspace(id: "w"), .existingWorktree(path: "/a"),
                                      .newWorktree(branchName: "b", baseBranch: nil), .newWorktree(branchName: nil, baseBranch: nil)]
    for choice in choices {
        let back = try JSONDecoder().decode(WorkspaceChoice.self, from: try JSONEncoder().encode(choice))
        #expect(back == choice)
    }
}

@Test func serverInfoFromBeforeWorkspaceChoiceStillDecodes() throws {
    let old = #"{"transport":"direct","sdkVersion":"0.14.0-beta.2","canPin":true,"canMarkUnread":false}"#
    let info = try JSONDecoder().decode(ServerInfo.self, from: Data(old.utf8))
    #expect(info.canWorkspaces == nil)
}

// MARK: - Worktree spec (Monocode's validateWorktreeSpec)

@Test func worktreeSpecFollowsGitBranchRules() {
    #expect(WorktreeSpec.problem(branchName: nil, baseBranch: nil) == nil)
    #expect(WorktreeSpec.problem(branchName: "  ", baseBranch: "") == nil)
    #expect(WorktreeSpec.problem(branchName: "feat/mobile-picker", baseBranch: "origin/main") == nil)
    for bad in ["-x", "/x", "x/", "a..b", "a//b", "x.lock", "x.", "a b", "a~b", "a^b", "a:b", "a?b", "a*b", "a[b", "a\\b", "a@{b",
                String(repeating: "a", count: 129)] {
        #expect(WorktreeSpec.problem(branchName: bad, baseBranch: nil) == "分支名称格式无效，请检查后重试。", "\(bad)")
    }
    #expect(WorktreeSpec.problem(branchName: "ok", baseBranch: "a..b") == "基线分支名称格式无效，请检查后重试。")
    #expect(WorktreeSpec.choice(branchName: " feat ", baseBranch: "  ") == .newWorktree(branchName: "feat", baseBranch: nil))
}

// MARK: - Idempotency key lifecycle

@Test func sendIdentityReusesTheKeyUntilTheInputsChange() {
    var made = 0
    let make = { () -> String in made += 1; return "key\(made)" }
    var identity = SendIdentity<String>()
    let first = identity.key(for: "a", make: make)
    // A double tap or 重试 of the same send keeps its key.
    #expect(identity.key(for: "a", make: make) == first)
    // Changed inputs are a different send.
    let second = identity.key(for: "b", make: make)
    #expect(second != first)
    // Going back to the earlier inputs is a new send too (only the latest is remembered).
    #expect(identity.key(for: "a", make: make) != first)
    identity.reset()
    #expect(identity.key(for: "a", make: make) == "key4")
}

@Test func sendIdentityRetryFindsItsKeyWithoutMakingOne() {
    var identity = SendIdentity<String>()
    #expect(identity.existingKey(for: "a") == nil)
    let key = identity.key(for: "a")
    #expect(identity.existingKey(for: "a") == key)
    #expect(identity.existingKey(for: "b") == nil)
}

@Test func aMismatchedAcknowledgementBlocksOnlyThatSend() {
    var identity = SendIdentity<String>()
    _ = identity.key(for: "a")
    identity.block()
    // The same inputs are refused: a retry must not reissue a send the daemon answered oddly.
    #expect(identity.isBlocked(for: "a"))
    // Changed inputs are a new send, with a new key, and unblock.
    #expect(!identity.isBlocked(for: "b"))
    _ = identity.key(for: "b")
    #expect(!identity.isBlocked(for: "a"))
    #expect(!identity.isBlocked(for: "b"))
    identity.block()
    identity.reset()
    #expect(!identity.isBlocked(for: "b"))
}

@Test func onlyTheBridgesNoReplayErrorsBlock() {
    #expect(SendIdentity<String>.isNoReplay(BridgeError.runtime("守护进程的确认不完整或与所选工作区不一致，请刷新列表确认，不要重试")))
    #expect(!SendIdentity<String>.isNoReplay(BridgeError.runtime("未连接")))
}
