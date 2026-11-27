import AVFAudio
import CaptionsCore
import Foundation
import Speech
import Synchronization
import os

private let log = Logger(subsystem: "com.yokomachi.g2captions", category: "transcriber")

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
    private let conversion = Mutex(ConversionState())
    /// 1回目の`finish()`の後始末。2回目以降はこれを待つだけにする。
    private let finishing = Mutex<Task<Void, Never>?>(nil)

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
        let (converted, newFailure) = conversion.withLock { state in
            state.convert(source, to: analyzerFormat)
        }
        // feedは高い頻度で呼ばれるので、失敗は形式か状態が変わったときだけ1回書く。
        switch newFailure {
        case .converterUnavailable: log.error("audio converter unavailable; dropping audio")
        case .conversionFailed: log.error("audio conversion failed; dropping audio")
        case nil: break
        }
        if let converted {
            input.yield(converted)
        }
    }

    func flush() async {
        do {
            try await analyzer.finalize(through: nil)
        } catch {
            log.error("finalize failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// 2回目以降は1回目の後始末が終わるのを待つだけにする。パイプラインは自分から終わったセッションにも`finish()`を呼ぶ。
    func finish() async {
        let task = finishing.withLock { task in
            if let task { return task }
            let created = Task {
                self.input.finish()
                do {
                    try await self.analyzer.finalizeAndFinishThroughEndOfInput()
                } catch {
                    log.error("finalize and finish failed: \(error.localizedDescription, privacy: .private)")
                }
                await self.reader.value
            }
            task = created
            return created
        }
        await task.value
    }
}

private enum ConversionFailure: Sendable {
    case converterUnavailable
    case conversionFailed
}

/// 変換器と、最後に起きた失敗。失敗が続く間は同じ失敗を二度知らせない。
private struct ConversionState {
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var failure: ConversionFailure?

    /// 変換した入力と、新しく起きた失敗を返す。ロックの外へ出すのでSendableな`AnalyzerInput`で包む。
    mutating func convert(
        _ source: AVAudioPCMBuffer, to format: AVAudioFormat
    ) -> (AnalyzerInput?, ConversionFailure?) {
        if inputFormat != source.format {
            inputFormat = source.format
            converter = AVAudioConverter(from: source.format, to: format)
            failure = nil
        }
        guard let converter else { return (nil, report(.converterUnavailable)) }
        let ratio = format.sampleRate / source.format.sampleRate
        let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            return (nil, report(.conversionFailed))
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
        if status == .error { return (nil, report(.conversionFailed)) }
        failure = nil
        return (output.frameLength > 0 ? AnalyzerInput(buffer: output) : nil, nil)
    }

    private mutating func report(_ new: ConversionFailure) -> ConversionFailure? {
        defer { failure = new }
        return failure == new ? nil : new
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
