import Foundation
import Testing
@testable import PaseoCore

private let hostA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
private let hostB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

@Test func lastPlaceRoundTripsAndRejectsGarbage() {
    let place = LastPlace(agentId: "x", savedAt: 5)
    #expect(LastPlace.decode(place.encoded()) == place)
    #expect(LastPlace.decode(Data("nope".utf8)) == nil)
    #expect(LastPlace.decode(LastPlace(agentId: "", savedAt: 1).encoded()) == nil)
}

@Test func lastPlaceMostRecentHostWins() {
    let winner = LastPlace.winner(of: [(hostA, LastPlace(agentId: "a", savedAt: 1)), (hostB, LastPlace(agentId: "b", savedAt: 9))])
    #expect(winner?.hostID == hostB)
    #expect(LastPlace.winner(of: []) == nil)
}

@Test func lastPlaceOnlyReopensLoadedUnarchivedAgents() {
    let place = LastPlace(agentId: "a", savedAt: 1)
    #expect(place.isOpenable { _ in (true, false) })
    #expect(!place.isOpenable { _ in (true, true) })
    #expect(!place.isOpenable { _ in (false, false) })
}

/// These share `LastPlaceStore`'s per-process memory of the last write, so they run one at a time.
@Suite(.serialized) struct LastPlaceStoreTests {
    @Test func lastPlaceSkipsRepeatedWrites() {
        let defaults = UserDefaults(suiteName: "LastPlaceTests-\(UUID().uuidString)")!
        let ref = AgentRef(hostID: UUID(), agentId: "a")
        LastPlaceStore.remember(ref, now: Date(timeIntervalSince1970: 10), defaults: defaults)
        LastPlaceStore.remember(ref, now: Date(timeIntervalSince1970: 20), defaults: defaults)
        #expect(LastPlaceStore.read(ref.hostID, defaults: defaults)?.savedAt == 10)
    }

    @Test func lastPlaceRevisitAfterAnotherHostRefreshesItsTime() {
        let defaults = UserDefaults(suiteName: "LastPlaceTests-\(UUID().uuidString)")!
        let a = AgentRef(hostID: UUID(), agentId: "a")
        let b = AgentRef(hostID: UUID(), agentId: "b")
        LastPlaceStore.remember(a, now: Date(timeIntervalSince1970: 10), defaults: defaults)
        LastPlaceStore.remember(b, now: Date(timeIntervalSince1970: 20), defaults: defaults)
        LastPlaceStore.remember(a, now: Date(timeIntervalSince1970: 30), defaults: defaults)
        #expect(LastPlaceStore.latest(among: [a.hostID, b.hostID], defaults: defaults)?.place.agentId == "a")
    }
}
