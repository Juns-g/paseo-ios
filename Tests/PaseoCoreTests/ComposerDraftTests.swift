import Foundation
import Testing
@testable import PaseoCore

private struct Photo: Identifiable { let id = UUID() }

@MainActor @Test func composerSeparatesSubmittedPayloadFromNextDraft() throws {
    let draft = ComposerDraft<Photo>()
    let photo = Photo()
    draft.text = " first "
    draft.images = [photo]
    draft.sourceAttachments = ["prior"]
    let first = try #require(draft.begin(alternate: false, decision: .send(steer: true)))
    #expect(first.text == "first" && first.images.first?.id == photo.id)
    #expect(first.attachments == ["prior"])
    #expect(draft.text.isEmpty && draft.images.isEmpty && draft.sourceAttachments.isEmpty)
    draft.text = "next"
    #expect(draft.begin(alternate: false, decision: .serverQueue) == nil)
    draft.succeed()
    #expect(draft.pending == nil && draft.text == "next")
    let second = try #require(draft.begin(alternate: false, decision: .serverQueue))
    #expect(second.id != first.id && second.decision == .serverQueue)
}

@MainActor @Test func composerRestoresPhotosAndReusesIdAndDecisionAfterFailure() throws {
    let draft = ComposerDraft<Photo>()
    let photo = Photo()
    draft.images = [photo]
    draft.sourceAttachments = ["prior"]
    let first = try #require(draft.begin(alternate: true, decision: .serverQueue))
    draft.fail()
    #expect(draft.images.first?.id == photo.id && draft.sourceAttachments == ["prior"])
    let retry = try #require(draft.begin(alternate: true, decision: .send(steer: true)))
    #expect(retry.id == first.id && retry.decision == .serverQueue)
    draft.text = "next"
    draft.fail()
    #expect(draft.text == "next" && draft.failed?.id == first.id)
    #expect(draft.begin(alternate: false, decision: .queue) == nil)
    let stillOriginal = try #require(draft.retry())
    #expect(stillOriginal.id == first.id && stillOriginal.images.first?.id == photo.id)
    draft.succeed()
    #expect(draft.text == "next" && draft.images.isEmpty && draft.sourceAttachments.isEmpty)
}

@MainActor @Test func composerOnlyCombinesDraftsOnExplicitRecovery() throws {
    let draft = ComposerDraft<Photo>()
    draft.text = "first"
    let first = try #require(draft.begin(alternate: false, decision: .send(steer: true)))
    draft.text = "next"
    draft.fail()
    #expect(draft.text == "next")
    draft.restore()
    #expect(draft.text == "first\nnext")
    let combined = try #require(draft.begin(alternate: false, decision: .send(steer: true)))
    #expect(combined.id != first.id)
}

@MainActor @Test func composerAnchorsOnlyTheExactEchoBeforeAcknowledgement() throws {
    let draft = ComposerDraft<Photo>()
    draft.text = "same"
    let sent = try #require(draft.begin(alternate: false, decision: .send(steer: true)))
    var row = TimelineRow(id: "r", seq: 1, kind: .user, text: sent.text, time: 1, messageId: "another")
    #expect(!sent.hasEcho(in: TimelineBuffer(rows: [row])))
    row.messageId = sent.id
    #expect(sent.hasEcho(in: TimelineBuffer(rows: [row])))
    row.kind = .assistant
    #expect(!sent.hasEcho(in: TimelineBuffer(rows: [row])))
    #expect(draft.pending != nil)
}
