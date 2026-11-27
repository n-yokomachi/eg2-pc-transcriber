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
    #expect(c.current.final.count == 1)
    #expect(c.current.final[0].count == Tuning.finalsMaxChars)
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

@Test func resetEmitsEmptyOnNextTick() {
    var c = CaptionComposer(); c.audioArrived(at: 0); c.setPartial("いや")
    #expect(c.tick(now: 0).payload != nil)
    c.reset()
    #expect(c.tick(now: 0.1).payload == .empty)
}

@Test func flushRearmsAfterAudio() {
    var c = CaptionComposer(); c.audioArrived(at: 0); c.setPartial("a")
    #expect(c.tick(now: 2.1).requestFlush == true)
    c.audioArrived(at: 3); c.setPartial("b")
    #expect(c.tick(now: 4.9).requestFlush == false)
    #expect(c.tick(now: 5.1).requestFlush == true)
}

@Test func noSilenceRulesBeforeAnyAudio() {
    var c = CaptionComposer(); c.setPartial("x"); c.commitFinal("確定"); c.setPartial("y")
    #expect(c.tick(now: 100).requestFlush == false)
    #expect(c.current == .init(final: ["確定"], partial: "y"))
}

@Test func dropsOldestWhenTotalExceedsMaxChars() {
    var c = CaptionComposer(); c.audioArrived(at: 0)
    c.commitFinal(String(repeating: "あ", count: 150))
    c.commitFinal(String(repeating: "い", count: 100))
    c.commitFinal(String(repeating: "う", count: 100))
    #expect(c.current.final == [String(repeating: "い", count: 100), String(repeating: "う", count: 100)])
}

@Test func lateFinalAfterClearShowsOnlyNewFinal() {
    var c = CaptionComposer(); c.audioArrived(at: 0); c.commitFinal("古い")
    _ = c.tick(now: 0)
    #expect(c.tick(now: 8.1).payload == .empty)
    c.commitFinal("新しい")
    #expect(c.tick(now: 8.6).payload == .init(final: ["新しい"], partial: ""))
}
