import AVFAudio
import Foundation
import Synchronization
import Testing

@testable import CaptionsCore

private final class EmitRecorder: Sendable {
    private let store = Mutex<[CaptionPayload]>([])
    var all: [CaptionPayload] { store.withLock { $0 } }
    func record(_ p: CaptionPayload) { store.withLock { $0.append(p) } }
}

private final class FakeSession: TranscriptionSession {
    let events: AsyncThrowingStream<TranscriptEvent, Error>
    private let continuation: AsyncThrowingStream<TranscriptEvent, Error>.Continuation
    private let counts = Mutex<(feed: Int, flush: Int, finish: Int)>((0, 0, 0))

    init() {
        (events, continuation) = AsyncThrowingStream.makeStream()
    }

    var feedCount: Int { counts.withLock { $0.feed } }
    var flushCount: Int { counts.withLock { $0.flush } }
    var finishCount: Int { counts.withLock { $0.finish } }

    func feed(_ chunk: AudioChunk) { counts.withLock { $0.feed += 1 } }
    func flush() async { counts.withLock { $0.flush += 1 } }
    func finish() async {
        counts.withLock { $0.finish += 1 }
        continuation.finish()
    }

    func fail(_ error: Error) { continuation.finish(throwing: error) }
}

private final class FakeTranscriber: Transcriber {
    private let made = Mutex<[FakeSession]>([])
    var sessions: [FakeSession] { made.withLock { $0 } }

    func makeSession(locale: Locale) async throws -> any TranscriptionSession {
        let s = FakeSession()
        made.withLock { $0.append(s) }
        return s
    }
}

private final class FakeTranslator: Translator, TranslatorFactory {
    private let calls = Mutex(0)
    var callCount: Int { calls.withLock { $0 } }

    func translate(_ text: String) async throws -> String {
        calls.withLock { $0 += 1 }
        return "訳:" + text
    }

    func make(source: SourceLanguage) async throws -> any Translator { self }
}

private struct TestError: Error {}

/// 呼ばれた訳を止めておき、テストが`resume`したときに返す。
private final class GatedTranslator: Translator, TranslatorFactory {
    private let waiting = Mutex<[(text: String, cont: CheckedContinuation<String, Error>)]>([])
    var pendingTexts: [String] { waiting.withLock { $0.map(\.text) } }

    func translate(_ text: String) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            waiting.withLock { $0.append((text, cont)) }
        }
    }

    func make(source: SourceLanguage) async throws -> any Translator { self }

    func resume(_ text: String) {
        let cont = waiting.withLock { list -> CheckedContinuation<String, Error>? in
            guard let i = list.firstIndex(where: { $0.text == text }) else { return nil }
            return list.remove(at: i).cont
        }
        cont?.resume(returning: "訳:" + text)
    }
}

private struct FailingTranslator: Translator, TranslatorFactory {
    func translate(_ text: String) async throws -> String { throw TestError() }
    func make(source: SourceLanguage) async throws -> any Translator { self }
}

private struct FailingFactory: TranslatorFactory {
    func make(source: SourceLanguage) async throws -> any Translator { throw TestError() }
}

private final class EndRecorder: Sendable {
    private let store = Mutex<[String]>([])
    var all: [String] { store.withLock { $0 } }
    func record(_ e: Error?) { store.withLock { $0.append(e.map { "\(type(of: $0))" } ?? "nil") } }
}

/// 別のタスクで進む処理が条件を満たすまで待つ。
private func waitUntil(_ condition: @Sendable () async -> Bool) async throws {
    for _ in 0..<2000 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("condition not met")
}

private struct Harness {
    let transcriber = FakeTranscriber()
    let translator = FakeTranslator()
    let emits = EmitRecorder()
    let ends = EndRecorder()
    let pipeline: CaptionPipeline

    init(translators: (any TranslatorFactory)? = nil) {
        let emits = self.emits
        let ends = self.ends
        pipeline = CaptionPipeline(
            transcriber: transcriber, translators: translators ?? translator,
            emit: { emits.record($0) }, onSessionEnded: { ends.record($0) })
    }
}

private func settings(_ language: SourceLanguage, _ display: DisplayMode) -> AppSettings {
    AppSettings(
        language: language, display: display, captureTarget: .allAudio,
        port: Tuning.defaultPort, token: "t", launchAtLogin: false)
}

private func makeChunk(isSilent: Bool = false) -> AudioChunk {
    let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    return AudioChunk(buffer: AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160)!, isSilent: isSilent)
}

@Test func japaneseIsNeverTranslated() async throws {
    let h = Harness()
    try await h.pipeline.start(settings: settings(.ja, .translated))
    let gen = await h.pipeline.generation
    await h.pipeline.handle(.final("こんにちは"), generation: gen)
    await h.pipeline.tick(now: 0)
    #expect(h.emits.all.last?.final == ["こんにちは"])
    #expect(h.translator.callCount == 0)
}

@Test func englishTranslatedFinalAndPartial() async throws {
    let h = Harness()
    try await h.pipeline.start(settings: settings(.en, .translated))
    let gen = await h.pipeline.generation
    await h.pipeline.handle(.partial("Hi"), generation: gen)
    await h.pipeline.tick(now: 0)
    #expect(h.emits.all.last?.partial == "訳:Hi")
    await h.pipeline.handle(.final("Hi there"), generation: gen)
    await h.pipeline.tick(now: 0.4)
    #expect(h.emits.all.last?.final == ["訳:Hi there"])
}

@Test func englishOriginalSkipsTranslation() async throws {
    let h = Harness()
    try await h.pipeline.start(settings: settings(.en, .original))
    let gen = await h.pipeline.generation
    await h.pipeline.handle(.final("Hi there"), generation: gen)
    await h.pipeline.tick(now: 0)
    #expect(h.emits.all.last?.final == ["Hi there"])
    #expect(h.translator.callCount == 0)
}

@Test func partialRetranslationIsThrottled() async throws {
    let h = Harness()
    try await h.pipeline.start(settings: settings(.en, .translated))
    let gen = await h.pipeline.generation
    for i in 0..<10 {
        let now = 0.1 * Double(i + 1)
        await h.pipeline.handle(.partial("words \(i)"), generation: gen)
        await h.pipeline.tick(now: now)
    }
    #expect(h.translator.callCount <= 2)
    #expect(h.translator.callCount >= 1)
}

@Test func restartDropsOldResults() async throws {
    let h = Harness()
    try await h.pipeline.start(settings: settings(.en, .translated))
    #expect(await h.pipeline.generation == 1)
    await h.pipeline.handle(.partial("old partial"), generation: 1)
    let before = h.emits.all.count
    try await h.pipeline.start(settings: settings(.ja, .translated))
    #expect(h.emits.all[before] == .empty)
    await h.pipeline.handle(.final("old"), generation: 1)
    await h.pipeline.tick(now: 0)
    #expect(!h.emits.all.contains { $0.final.contains("old") })
    #expect(h.transcriber.sessions.first?.finishCount == 1)
}

@Test func silenceFlushesTranscriber() async throws {
    let h = Harness()
    try await h.pipeline.start(settings: settings(.ja, .translated))
    let gen = await h.pipeline.generation
    await h.pipeline.audio(makeChunk(), at: 0)
    await h.pipeline.handle(.partial("途中の文"), generation: gen)
    await h.pipeline.tick(now: 2.1)
    let session = try #require(h.transcriber.sessions.first)
    #expect(session.feedCount == 1)
    #expect(session.flushCount == 1)
}

@Test func silentChunksCountAsSilence() async throws {
    let h = Harness()
    try await h.pipeline.start(settings: settings(.ja, .translated))
    let gen = await h.pipeline.generation
    await h.pipeline.audio(makeChunk(), at: 0)
    await h.pipeline.handle(.partial("途中の文"), generation: gen)
    await h.pipeline.tick(now: 0)
    // 出力を開いたままのアプリは無音でも0のバッファを送り続ける
    for i in 1...20 {
        await h.pipeline.audio(makeChunk(isSilent: true), at: Double(i) * 0.4)
    }
    await h.pipeline.tick(now: 2.1)
    let session = try #require(h.transcriber.sessions.first)
    #expect(session.feedCount == 21)
    #expect(session.flushCount == 1)
    await h.pipeline.tick(now: 8.1)
    #expect(h.emits.all.last == .empty)
}

@Test func finalsKeepArrivalOrder() async throws {
    let gate = GatedTranslator()
    let h = Harness(translators: gate)
    try await h.pipeline.start(settings: settings(.en, .translated))
    let gen = await h.pipeline.generation
    let first = Task { await h.pipeline.handle(.final("A"), generation: gen) }
    try await waitUntil { gate.pendingTexts == ["A"] }
    await h.pipeline.handle(.final("B"), generation: gen)
    gate.resume("A")
    try await waitUntil { gate.pendingTexts == ["B"] }
    gate.resume("B")
    await first.value
    await h.pipeline.tick(now: 0)
    #expect(h.emits.all.last?.final == ["訳:A", "訳:B"])
}

@Test func partialTranslationDroppedWhenFinalArrives() async throws {
    let gate = GatedTranslator()
    let h = Harness(translators: gate)
    try await h.pipeline.start(settings: settings(.en, .translated))
    let gen = await h.pipeline.generation
    await h.pipeline.handle(.partial("Hel"), generation: gen)
    let ticking = Task { await h.pipeline.tick(now: 0) }
    try await waitUntil { gate.pendingTexts == ["Hel"] }
    let finishing = Task { await h.pipeline.handle(.final("Hello"), generation: gen) }
    try await waitUntil { gate.pendingTexts == ["Hel", "Hello"] }
    gate.resume("Hel")
    await ticking.value
    gate.resume("Hello")
    await finishing.value
    await h.pipeline.tick(now: 0.4)
    #expect(!h.emits.all.contains { $0.partial == "訳:Hel" })
    #expect(h.emits.all.last == CaptionPayload(final: ["訳:Hello"], partial: ""))
}

@Test func restartDropsInFlightTranslation() async throws {
    let gate = GatedTranslator()
    let h = Harness(translators: gate)
    try await h.pipeline.start(settings: settings(.en, .translated))
    let gen = await h.pipeline.generation
    let pending = Task { await h.pipeline.handle(.final("old"), generation: gen) }
    try await waitUntil { gate.pendingTexts == ["old"] }
    try await h.pipeline.start(settings: settings(.ja, .translated))
    let before = h.emits.all.count
    gate.resume("old")
    await pending.value
    await h.pipeline.tick(now: 0)
    #expect(h.emits.all.count == before)
}

@Test func failedTranslationShowsOriginal() async throws {
    let failing = Harness(translators: FailingTranslator())
    try await failing.pipeline.start(settings: settings(.en, .translated))
    await failing.pipeline.handle(.final("Hi"), generation: await failing.pipeline.generation)
    await failing.pipeline.tick(now: 0)
    #expect(failing.emits.all.last?.final == ["Hi"])

    let noFactory = Harness(translators: FailingFactory())
    try await noFactory.pipeline.start(settings: settings(.en, .translated))
    await noFactory.pipeline.handle(.final("Hi"), generation: await noFactory.pipeline.generation)
    await noFactory.pipeline.tick(now: 0)
    #expect(noFactory.emits.all.last?.final == ["Hi"])
}

@Test func transcriptionFailureClearsCaptionsAndReports() async throws {
    let h = Harness()
    try await h.pipeline.start(settings: settings(.ja, .translated))
    let gen = await h.pipeline.generation
    await h.pipeline.handle(.partial("途中の文"), generation: gen)
    await h.pipeline.tick(now: 0)
    #expect(h.emits.all.last?.partial == "途中の文")
    let session = try #require(h.transcriber.sessions.first)
    session.fail(TestError())
    try await waitUntil { !h.ends.all.isEmpty }
    #expect(h.emits.all.last == .empty)
    #expect(h.ends.all == ["TestError"])
}

@Test func stopDoesNotReportSessionEnd() async throws {
    let h = Harness()
    try await h.pipeline.start(settings: settings(.ja, .translated))
    await h.pipeline.stop()
    try await Task.sleep(for: .milliseconds(20))
    #expect(h.ends.all.isEmpty)
}
