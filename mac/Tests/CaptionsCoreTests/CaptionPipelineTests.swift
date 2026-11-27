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

private struct Harness {
    let transcriber = FakeTranscriber()
    let translator = FakeTranslator()
    let emits = EmitRecorder()
    let pipeline: CaptionPipeline

    init() {
        let emits = self.emits
        pipeline = CaptionPipeline(
            transcriber: transcriber, translators: translator, emit: { emits.record($0) })
    }
}

private func settings(_ language: SourceLanguage, _ display: DisplayMode) -> AppSettings {
    AppSettings(
        language: language, display: display, captureTarget: .allAudio,
        port: Tuning.defaultPort, token: "t", launchAtLogin: false)
}

private func makeChunk() -> AudioChunk {
    let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    return AudioChunk(buffer: AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160)!)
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
