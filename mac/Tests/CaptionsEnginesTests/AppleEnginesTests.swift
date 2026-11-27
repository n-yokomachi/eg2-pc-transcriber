import AVFAudio
import CaptionsCore
import Foundation
import Speech
import Synchronization
import Testing
import Translation

@testable import CaptionsEngines

private let sentence = "Thanks everyone for joining today."

private func speechAvailable(_ language: SourceLanguage) async -> Bool {
    let wanted = language.locale.identifier(.bcp47)
    return await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == wanted }
}

private func translationInstalled(_ language: SourceLanguage) async -> Bool {
    await TranslationReadiness.status(source: language) == .installed
}

/// `say`で英文の音声を一時ファイルに作り、約0.1秒ずつのチャンクにして返す。ファイルは読んだら消す。
private func spokenChunks(_ text: String) throws -> [AudioChunk] {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("AppleEnginesTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("speech.aiff")

    if try runSay(["-v", "Samantha", "-o", url.path, text]) != 0 {
        #expect(try runSay(["-o", url.path, text]) == 0)
    }

    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    let chunkFrames = AVAudioFrameCount(format.sampleRate * 0.1)
    var chunks: [AudioChunk] = []
    while file.framePosition < file.length {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames))
        try file.read(into: buffer, frameCount: chunkFrames)
        if buffer.frameLength == 0 { break }
        chunks.append(AudioChunk(buffer: buffer))
    }
    return chunks
}

private func runSay(_ arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    process.arguments = arguments
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

private func waitUntil(_ timeout: Duration, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(50))
    }
}

private final class EventRecorder: Sendable {
    private let store = Mutex<[TranscriptEvent]>([])
    var all: [TranscriptEvent] { store.withLock { $0 } }
    var finals: [String] {
        all.compactMap { if case .final(let text) = $0 { text } else { nil } }
    }
    func record(_ event: TranscriptEvent) { store.withLock { $0.append(event) } }
}

private func startRecording(_ session: any TranscriptionSession) -> (EventRecorder, Task<Void, Error>) {
    let recorder = EventRecorder()
    let task = Task {
        for try await event in session.events { recorder.record(event) }
    }
    return (recorder, task)
}

/// 音声のテストを並列に動かすと、アナライザーごとにモデルをコンパイルして一時領域の空きを使い切り、
/// `No space left on device`で失敗することがある。1件ずつ実行する。
@Suite(.serialized)
struct AppleEnginesTests {
    @Test(.enabled { await speechAvailable(.en) })
    func transcribesSpokenEnglish() async throws {
        let chunks = try spokenChunks(sentence)
        let session = try await AppleTranscriber().makeSession(locale: SourceLanguage.en.locale)
        let (recorder, reading) = startRecording(session)

        for chunk in chunks { session.feed(chunk) }
        await session.finish()
        try await reading.value

        let joined = recorder.finals.joined(separator: " ").lowercased()
        #expect(joined.contains("joining today"), "finals: \(recorder.finals)")
        #expect(!recorder.all.contains(.final("")) && !recorder.all.contains(.partial("")))
    }

    @Test(.enabled { await speechAvailable(.en) })
    func flushFinalizesPendingPartial() async throws {
        let chunks = try spokenChunks(sentence)
        let session = try await AppleTranscriber().makeSession(locale: SourceLanguage.en.locale)
        let (recorder, reading) = startRecording(session)

        for chunk in chunks.prefix(chunks.count / 2) { session.feed(chunk) }
        // アナライザーが入力を読む前にflushすると、そこまでの音声が確定されずに終わることがある。
        // パイプラインは音声が`silenceCommitAfter`だけ届かなかったときにflushするので、同じだけ待ってから呼ぶ。
        try await Task.sleep(for: .seconds(Tuning.silenceCommitAfter))
        await session.flush()

        // finish()も途中の文を確定させるので、finishより前に.finalが届くことを確かめる。
        try await waitUntil(.seconds(30)) { !recorder.finals.isEmpty }
        let finalsBeforeFinish = recorder.finals

        await session.finish()
        try await reading.value
        #expect(!finalsBeforeFinish.isEmpty)
    }

    @Test(.enabled { await translationInstalled(.en) })
    func translatesToJapanese() async throws {
        let translator = try await AppleTranslatorFactory().make(source: .en)
        let result = try await translator.translate(sentence)
        let japanese = result.unicodeScalars.contains {
            (0x3040...0x309F).contains($0.value) || (0x30A0...0x30FF).contains($0.value)
                || (0x4E00...0x9FFF).contains($0.value)
        }
        #expect(japanese, "result: \(result)")
    }

    @Test(.enabled { await speechAvailable(.en) })
    func finishTwiceIsSafe() async throws {
        let chunks = try spokenChunks(sentence)
        let session = try await AppleTranscriber().makeSession(locale: SourceLanguage.en.locale)
        let (recorder, reading) = startRecording(session)

        for chunk in chunks { session.feed(chunk) }
        await session.finish()
        try await reading.value
        let eventsAfterFirst = recorder.all

        // 2回目は何もしない。すぐに戻り、終わった後のfeedやflushも何も起こさない。
        let start = ContinuousClock.now
        await session.finish()
        session.feed(chunks[0])
        await session.flush()
        await session.finish()
        #expect(ContinuousClock.now - start < .seconds(1))
        #expect(recorder.all == eventsAfterFirst)
    }

    @Test(.enabled { await speechAvailable(.en) })
    func secondFinishWaitsForFirst() async throws {
        let chunks = try spokenChunks(sentence)
        let session = try await AppleTranscriber().makeSession(locale: SourceLanguage.en.locale)
        let ended = Mutex(false)
        let reading = Task {
            for try await _ in session.events {}
            ended.withLock { $0 = true }
        }

        for chunk in chunks { session.feed(chunk) }
        let first = Task { await session.finish() }
        // 1回目が始まってから2回目を呼ぶ。2回目は1回目が終わる（eventsが終わる）まで戻らない。
        try await Task.sleep(for: .milliseconds(50))
        await session.finish()
        // eventsを読むタスクが終わりを受け取るまでの少しの遅れだけを待つ。1回目の後始末は数秒かかる。
        let deadline = ContinuousClock.now + .milliseconds(300)
        while !ended.withLock({ $0 }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(ended.withLock { $0 })

        await first.value
        try await reading.value
    }
}
