import Foundation
import Testing
@testable import PaseoCore

@Test func ageIsCompact() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(RelativeTime.age(of: now.addingTimeInterval(-20), now: now) == "刚刚")
    #expect(RelativeTime.age(of: now.addingTimeInterval(20), now: now) == "刚刚")
    #expect(RelativeTime.age(of: now.addingTimeInterval(-5 * 60), now: now) == "5分")
    #expect(RelativeTime.age(of: now.addingTimeInterval(-3 * 3600 - 59), now: now) == "3时")
    #expect(RelativeTime.age(of: now.addingTimeInterval(-2 * 86_400), now: now) == "2天")
}

@Test func projectColorIsStableAndNeverNeutral() {
    // Same hash as the desktop's tabGroupColor: (hash * 31 + code) >>> 0.
    var hash: UInt32 = 0
    for unit in "paseo".utf16 { hash = hash &* 31 &+ UInt32(unit) }
    #expect(ProjectColor.index(for: "paseo") == Int(hash % 8) + 1)
    for name in ["", "a", "paseo-ios", "很长的项目名称", String(repeating: "x", count: 500)] {
        let index = ProjectColor.index(for: name)
        #expect((1..<ProjectColor.palette.count).contains(index))
        #expect(ProjectColor.index(for: name) == index)
    }
}
