import Foundation
import Testing

@testable import CaptionsCore

@Test func throttlesAndSkipsUnchanged() {
    var c = CaptionComposer(); c.audioArrived(at: 0); c.setPartial("いや")
    #expect(c.tick(now: 0.0).payload == .init(final: [], partial: "いや"))
    c.setPartial("いやなりたく"); #expect(c.tick(now: 0.2).payload == nil)
    #expect(c.tick(now: 0.4).payload?.partial == "いやなりたく")
    #expect(c.tick(now: 0.9).payload == nil)
}

@Test func keepsFinalsWithinLimits() {
    var c = CaptionComposer(); c.audioArrived(at: 0)
    for i in 0..<6 { c.commitFinal("文\(i)") }
    #expect(c.current.final == ["文2", "文3", "文4", "文5"])
    c.commitFinal(String(repeating: "あ", count: 400))
    #expect(c.current.final.joined().count <= Tuning.finalsMaxChars)
    #expect(c.current.final.last!.hasSuffix("あ"))
}

@Test func silenceRequestsFlushOnceThenClears() {
    var c = CaptionComposer(); c.audioArrived(at: 0); c.setPartial("途中の文")
    _ = c.tick(now: 0)
    #expect(c.tick(now: 1.9).requestFlush == false)
    #expect(c.tick(now: 2.1).requestFlush == true)
    #expect(c.tick(now: 2.6).requestFlush == false)
    c.commitFinal("途中の文。")
    #expect(c.tick(now: 2.7).payload == .init(final: ["途中の文。"], partial: ""))
    #expect(c.tick(now: 8.1).payload == .empty)
    c.audioArrived(at: 9); c.setPartial("再開")
    #expect(c.tick(now: 9).payload == .init(final: [], partial: "再開"))
}
