import CoreGraphics
import Testing
@testable import PaseoCore

// A row in a narrow iPad sidebar: "⑂ master · 项目 · 工作区" (260 pt), floor "⑂ master" (70),
// model "GPT-6.1 Sol" (90). With "↳ 1 运行中" taking its share, what is left for the two flexible parts:

@Test func theModelKeepsItsNameWhileThePlaceIsAboveItsFloor() {
    let share = RowMetaWidths.allocate(available: 200, place: 260, placeFloor: 70, model: 90)
    #expect(share == (110, 90))
}

@Test func belowTheFloorTheModelGivesWayNotTheBranch() {
    // The case that once cut the branch to "mast": the count and the model took their full widths first.
    let share = RowMetaWidths.allocate(available: 140, place: 260, placeFloor: 70, model: 90)
    #expect(share == (70, 70))
    let tight = RowMetaWidths.allocate(available: 50, place: 260, placeFloor: 70, model: 90)
    #expect(tight == (50, 0))
}

@Test func everythingFitsAtItsOwnWidth() {
    #expect(RowMetaWidths.allocate(available: 400, place: 260, placeFloor: 70, model: 90) == (260, 90))
    // A short branch is its own floor.
    #expect(RowMetaWidths.allocate(available: 100, place: 40, placeFloor: 70, model: 90) == (40, 60))
    #expect(RowMetaWidths.allocate(available: -20, place: 40, placeFloor: 70, model: 90) == (0, 0))
}

@Test func theTwoPartsNeverOverrunTheLine() {
    for available in stride(from: CGFloat(0), through: 400, by: 7) {
        for place in stride(from: CGFloat(0), through: 300, by: 23) {
            for model in stride(from: CGFloat(0), through: 150, by: 31) {
                let share = RowMetaWidths.allocate(available: available, place: place, placeFloor: 70, model: model)
                #expect(share.place + share.model <= max(available, 0) + 0.001 || share == (place, model))
                #expect(share.place <= place && share.model <= model && share.place >= 0 && share.model >= 0)
                #expect(share.place >= min(70, place, available))
            }
        }
    }
}

// MARK: - Following the reply

@Test func aDragThatLeavesTheEndStopsFollowing() {
    // Content 9000 tall in a 800 viewport: the end is offset 8200. A drag up from the end passes through
    // offsets near it first; the follow state is what the last of them says.
    var following = true
    for offset in stride(from: CGFloat(8200), through: 7400, by: -10) {
        following = TranscriptFollow.follows(contentHeight: 9000, viewportHeight: 800, offset: offset)
    }
    #expect(!following)
    // Dragged (or flung) back to the end: following again.
    #expect(TranscriptFollow.follows(contentHeight: 9000, viewportHeight: 800, offset: 8150))
    #expect(TranscriptFollow.follows(contentHeight: 9000, viewportHeight: 800, offset: 8260))
    // Shorter than the screen: always at the end.
    #expect(TranscriptFollow.follows(contentHeight: 500, viewportHeight: 800, offset: 0))
}
