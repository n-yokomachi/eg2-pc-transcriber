import AVFAudio
import CaptionsCore
import Foundation
import Speech
import Synchronization

public enum AppleEngineError: Error {
    case audioFormatUnavailable
}

/// Speechの`SpeechTranscriber`で文字起こしする。
public struct AppleTranscriber: Transcriber {
    public init() {}

    public func makeSession(locale: Locale) async throws -> any TranscriptionSession {
        try await AppleTranscriptionSession.start(locale: locale)
    }
}

/// `SpeechTranscriber`と`SpeechAnalyzer`をこのクラスの中に閉じる。`feed`だけが高い頻度で別のスレッドから呼ばれる。
final class AppleTranscriptionSession: TranscriptionSession, @unchecked Sendable {
    let events: AsyncThrowingStream<TranscriptEvent, Error>

    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let analyzerFormat: AVAudioFormat
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let reader: Task<Void, Never>
    /// 入力の形式が変わったら作り直す変換器。`feed`の中でだけ触る。
    private let converter = Mutex<AVAudioConverter?>(nil)
    private let finishing = Mutex(false)

    static func start(locale: Locale) async throws -> AppleTranscriptionSession {
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw AppleEngineError.audioFormatUnavailable
        }
        try await analyzer.prepareToAnalyze(in: format)
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        do {
            try await analyzer.start(inputSequence: stream)
        } catch {
            input.finish()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return AppleTranscriptionSession(
            transcriber: transcriber, analyzer: analyzer, analyzerFormat: format, input: input)
    }

    private init(
        transcriber: SpeechTranscriber, analyzer: SpeechAnalyzer, analyzerFormat: AVAudioFormat,
        input: AsyncStream<AnalyzerInput>.Continuation
    ) {
        self.transcriber = transcriber
        self.analyzer = analyzer
        self.analyzerFormat = analyzerFormat
        self.input = input

        let (events, output) = AsyncThrowingStream<TranscriptEvent, Error>.makeStream()
        self.events = events
        let results = transcriber.results
        let reader = Task {
            do {
                for try await result in results {
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty { continue }
                    output.yield(result.isFinal ? .final(text) : .partial(text))
                }
                output.finish()
            } catch {
                output.finish(throwing: error)
            }
        }
        self.reader = reader
        // 言語の切り替えや一時停止で`events`を捨てたときにアナライザーを残さない。
        output.onTermination = { [analyzer] _ in
            input.finish()
            reader.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    func feed(_ chunk: AudioChunk) {
        let source = chunk.buffer
        guard source.frameLength > 0 else { return }
        let converted: AVAudioPCMBuffer? = converter.withLock { converter in
            if converter?.inputFormat != source.format {
                converter = AVAudioConverter(from: source.format, to: analyzerFormat)
            }
            guard let converter else { return nil }
            let ratio = analyzerFormat.sampleRate / source.format.sampleRate
            let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 64
            guard let output = AVAudioPCMBuffer(pcmFormat: analyzerFormat, frameCapacity: capacity) else {
                return nil
            }
            let pending = PendingInput(source)
            let status = converter.convert(to: output, error: nil) { _, inputStatus in
                guard let buffer = pending.take() else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                inputStatus.pointee = .haveData
                return buffer
            }
            guard status != .error, output.frameLength > 0 else { return nil }
            return output
        }
        if let converted {
            input.yield(AnalyzerInput(buffer: converted))
        }
    }

    func flush() async {
        try? await analyzer.finalize(through: nil)
    }

    /// 2回目以降は何もしない。パイプラインは自分から終わったセッションにも`finish()`を呼ぶ。
    func finish() async {
        guard finishing.withLock({ finishing in
            defer { finishing = true }
            return !finishing
        }) else { return }
        input.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        await reader.value
    }
}

/// 変換器に1つのバッファを1回だけ渡す。`convert(to:error:withInputFrom:)`は入力のブロックを
/// 呼び出し元のスレッドで同期に呼ぶので、ブロックの外と同時に触られることはない。
private final class PendingInput: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}
