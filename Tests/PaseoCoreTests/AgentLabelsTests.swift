import Testing
@testable import PaseoCore

@Test func labelsAreKeyValuePairsLikeTheOfficialCLI() throws {
    #expect(try AgentLabels.parse("area=ui").get() == ["area": "ui"])
    #expect(try AgentLabels.parse(" 优先级 ＝ 高 ，area=ui、empty=").get() == ["优先级": "高", "area": "ui", "empty": ""])
    #expect(try AgentLabels.parse("a=b=c").get() == ["a": "b=c"])
}

@Test func bareTextIsNotALabel() {
    // "我的：" with nothing after it used to be saved as a key with value "true"; the official CLI rejects it.
    #expect(AgentLabels.parse("我的：") == .failure(.missingValue("我的：")))
    #expect(AgentLabels.parse("=x") == .failure(.missingValue("=x")))
    #expect(AgentLabels.parse("  ") == .failure(.empty))
    #expect(AgentLabels.parse("paseo.parent-agent-id=1") == .failure(.reservedKey("paseo.parent-agent-id")))
}
