import AVFAudio
import Foundation
import os

public enum TranscriptEvent: Sendable, Equatable {
    case partial(String)
    case final(String)
}

public protocol Transcriber: Sendable {
    func makeSession(locale: Locale) async throws -> any TranscriptionSession
}

public protocol TranscriptionSession: Sendable {
    var events: AsyncThrowingStream<TranscriptEvent, Error> { get }
    func feed(_ chunk: AudioChunk)
    /// そこまでの音声の途中の文を確定させる。
    func flush() async
    /// 後始末をして`events`を終える。
    func finish() async
}

/// 取り込んだ音声の1区切り。バッファは作った側が以後書き換えない前提で受け渡す。
public struct AudioChunk: @unchecked Sendable {
    public let buffer: AVAudioPCMBuffer
    /// 振幅が`Tuning.silencePeakThreshold`に届かない区切り。無音の判定に使う。
    public let isSilent: Bool

    public init(buffer: AVAudioPCMBuffer, isSilent: Bool = false) {
        self.buffer = buffer
        self.isSilent = isSilent
    }
}

public protocol Translator: Sendable {
    func translate(_ text: String) async throws -> String
}

public protocol TranslatorFactory: Sendable {
    func make(source: SourceLanguage) async throws -> any Translator
}

/// 文字起こしの結果を必要なら訳して字幕に組み立て、`emit`に渡す。
/// タイマーは持たず、呼び出し側が`tick(now:)`を定期的に呼ぶ。
/// actorの再入があるので、`await`のあとは必ず`generation`を確認して古い結果を捨てる。
public actor CaptionPipeline {
    private let transcriber: any Transcriber
    private let translators: any TranslatorFactory
    private let emit: @Sendable (CaptionPayload) -> Void
    private let onSessionEnded: @Sendable (Error?) -> Void
    private let log = Logger(subsystem: "com.yokomachi.g2captions", category: "pipeline")

    public private(set) var generation = 0

    private var session: (any TranscriptionSession)?
    private var reader: Task<Void, Never>?
    private var translator: (any Translator)?
    private var composer = CaptionComposer()

    /// 届いた順に訳す確定の文。`generation`は届いたときの値。
    private var pendingFinals: [(text: String, generation: Int)] = []
    private var drainingFinals = false

    /// 最新の途中の文（原文）と、いま字幕に出している途中の文。
    private var partialSource = ""
    private var partialShown = ""
    private var lastTranslatedPartial = ""
    private var lastPartialTranslation: TimeInterval = -.infinity
    private var translatingPartial = false
    /// 確定の文が届くたびに増やし、訳している最中の途中の文が古くなったかを見分ける。
    private var finalEpoch = 0

    public init(
        transcriber: any Transcriber, translators: any TranslatorFactory,
        emit: @escaping @Sendable (CaptionPayload) -> Void,
        onSessionEnded: @escaping @Sendable (Error?) -> Void = { _ in }
    ) {
        self.transcriber = transcriber
        self.translators = translators
        self.emit = emit
        self.onSessionEnded = onSessionEnded
    }

    public func start(settings: AppSettings) async throws {
        generation += 1
        let gen = generation
        await tearDown()
        emit(.empty)

        var newTranslator: (any Translator)?
        if settings.needsTranslation {
            // 訳せないときは原文を出す。
            newTranslator = try? await translators.make(source: settings.language)
            guard gen == generation else { return }
            if newTranslator == nil {
                log.error("translator unavailable; showing originals")
            }
        }

        let newSession: any TranscriptionSession
        do {
            newSession = try await transcriber.makeSession(locale: settings.language.locale)
        } catch {
            // 別のstartやstopに追い越されていたら、その失敗はもう呼び出し側に関係がない。
            guard gen == generation else { return }
            log.error("transcription session could not start")
            throw error
        }
        guard gen == generation else {
            await newSession.finish()
            return
        }
        translator = newTranslator
        session = newSession
        log.info("session started")
        reader = Task { [weak self] in
            var failure: Error?
            do {
                for try await event in newSession.events {
                    await self?.handle(event, generation: gen)
                }
            } catch {
                failure = error
            }
            await self?.sessionEnded(failure, generation: gen)
        }
    }

    public func stop() async {
        generation += 1
        log.info("session stopped")
        await tearDown()
        emit(.empty)
    }

    public func audio(_ chunk: AudioChunk, at time: TimeInterval) {
        guard let session else { return }
        session.feed(chunk)
        // 出力を開いたままのアプリは無音の間も0のバッファを送り続けるので、無音の区切りは音声として数えない。
        if !chunk.isSilent {
            composer.audioArrived(at: time)
        }
    }

    public func tick(now: TimeInterval) async {
        guard let session else { return }
        let gen = generation
        await retranslatePartialIfDue(now: now)
        guard gen == generation else { return }

        let result = composer.tick(now: now)
        if let payload = result.payload {
            emit(payload)
        }
        if result.requestFlush {
            await session.flush()
        }
    }

    public func handle(_ event: TranscriptEvent, generation gen: Int) async {
        guard gen == generation else { return }
        switch event {
        case .partial(let text):
            partialSource = text
            if translator == nil || text.isEmpty {
                lastTranslatedPartial = text
                showPartial(text)
            }
        case .final(let text):
            finalEpoch += 1
            partialSource = ""
            lastTranslatedPartial = ""
            partialShown = ""
            if translator == nil {
                commit(text)
            } else {
                pendingFinals.append((text, gen))
                await drainFinals()
            }
        }
    }

    // MARK: - 内部

    /// 文字起こしが自分から終わったときの後始末。stopやstartで終えたときは`generation`が違うので何もしない。
    private func sessionEnded(_ error: Error?, generation gen: Int) async {
        guard gen == generation else { return }
        generation += 1
        if error == nil {
            log.info("session ended")
        } else {
            log.error("session ended with error")
        }
        await tearDown()
        emit(.empty)
        onSessionEnded(error)
    }

    private func tearDown() async {
        let old = session
        session = nil
        translator = nil
        reader?.cancel()
        reader = nil
        pendingFinals = []
        partialSource = ""
        partialShown = ""
        lastTranslatedPartial = ""
        lastPartialTranslation = -.infinity
        composer.reset()
        await old?.finish()
    }

    /// 確定の文を1つずつ訳す。訳している間に届いた文は列に並べ、同じループで順に処理する。
    private func drainFinals() async {
        guard !drainingFinals else { return }
        drainingFinals = true
        defer { drainingFinals = false }
        while !pendingFinals.isEmpty {
            let item = pendingFinals.removeFirst()
            guard item.generation == generation else { continue }
            guard let translator else {
                commit(item.text)
                continue
            }
            let translated = (try? await translator.translate(item.text)) ?? item.text
            guard item.generation == generation else { continue }
            commit(translated)
        }
    }

    private func retranslatePartialIfDue(now: TimeInterval) async {
        guard let translator, !translatingPartial,
            !partialSource.isEmpty, partialSource != lastTranslatedPartial,
            now - lastPartialTranslation >= Tuning.partialRetranslateInterval
        else { return }
        let text = partialSource
        let gen = generation
        let epoch = finalEpoch
        translatingPartial = true
        lastPartialTranslation = now
        lastTranslatedPartial = text
        let translated = (try? await translator.translate(text)) ?? text
        translatingPartial = false
        guard gen == generation, epoch == finalEpoch else { return }
        showPartial(translated)
    }

    private func showPartial(_ text: String) {
        partialShown = text
        composer.setPartial(text)
    }

    /// 確定の文を加える。確定のあとに届いた途中の文はそのまま残す。
    private func commit(_ text: String) {
        composer.commitFinal(text)
        composer.setPartial(partialShown)
    }
}
