import Foundation
import Testing

@testable import CaptionsCore

@Test func encodesCaptionFlat() throws {
    let d = ServerMessage.caption(.init(final: ["それは計画になかった。"], partial: "でも、やるしか")).encoded()
    let o = try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any])
    #expect(Set(o.keys) == ["type", "final", "partial"])
    #expect(o["type"] as? String == "caption")
    #expect(o["partial"] as? String == "でも、やるしか")
    #expect(o["final"] as? [String] == ["それは計画になかった。"])
}

@Test func encodesStateFlat() throws {
    let d = ServerMessage.state(.init(language: .en, display: .translated, running: true, paused: false))
        .encoded()
    let o = try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any])
    #expect(Set(o.keys) == ["type", "language", "display", "running", "paused"])
    #expect(o["type"] as? String == "state")
    #expect(o["language"] as? String == "en")
    #expect(o["display"] as? String == "translated")
    #expect(o["running"] as? Bool == true)
    #expect(o["paused"] as? Bool == false)
}

@Test func emptyCaption() {
    #expect(CaptionPayload.empty == CaptionPayload(final: [], partial: ""))
}

@Test func decodesAllowedClientMessages() {
    #expect(ClientMessage.decode(Data(#"{"type":"hello","token":"abc"}"#.utf8)) == .hello(token: "abc"))
    #expect(
        ClientMessage.decode(Data(#"{"type":"setSettings","language":"en","display":"original"}"#.utf8))
            == .setSettings(language: .en, display: .original))
    #expect(ClientMessage.decode(Data(#"{"type":"setPaused","paused":true}"#.utf8)) == .setPaused(true))
}

@Test func rejectsEverythingElse() {
    for s in [
        #"{"type":"setSettings","language":"en","display":"original","port":1}"#,
        #"{"type":"setSettings","language":"fr","display":"original"}"#,
        #"{"type":"setSettings","language":"en"}"#,
        #"{"type":"hello"}"#, #"{"type":"hello","token":1}"#,
        #"{"type":"setPaused","paused":"yes"}"#,
        #"{"type":"setCaptureTarget","app":"x"}"#, #"not json"#, #"{}"#, #"[]"#,
    ] {
        #expect(ClientMessage.decode(Data(s.utf8)) == nil, "\(s)")
    }
    #expect(ClientMessage.decode(Data(count: Tuning.maxMessageBytes + 1)) == nil)
}
