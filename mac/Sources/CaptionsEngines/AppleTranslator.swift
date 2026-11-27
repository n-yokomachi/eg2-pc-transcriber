import CaptionsCore
import Foundation
import Synchronization
import Translation

/// 翻訳の先の言語。日本語だけ。
private let targetLanguage = Locale.Language(identifier: "ja")

extension SourceLanguage {
    /// 翻訳の元の言語。地域を付けない。`en_US`の`Locale.language`（`en-US`）を渡すと、
    /// `LanguageAvailability`は`.installed`を返すのに`TranslationSession(installedSource:)`の翻訳は`notInstalled`で失敗する。
    var translationLanguage: Locale.Language {
        Locale.Language(identifier: rawValue)
    }
}

/// Translationの`TranslationSession`で日本語に訳す。
public struct AppleTranslatorFactory: TranslatorFactory {
    public init() {}

    public func make(source: SourceLanguage) async throws -> any Translator {
        AppleTranslator(source: source.translationLanguage)
    }
}

/// `TranslationSession`をこのクラスの中に閉じ、`translate`を届いた順に1つずつ実行する。
final class AppleTranslator: Translator, @unchecked Sendable {
    private let session: TranslationSession
    /// 最後に積んだ翻訳。次の翻訳はこれが終わるのを待ってから始める。
    private let tail = Mutex<Task<Void, Never>?>(nil)

    init(source: Locale.Language) {
        session = TranslationSession(installedSource: source, target: targetLanguage)
    }

    func translate(_ text: String) async throws -> String {
        let task: Task<String, Error> = tail.withLock { tail in
            let previous = tail
            let task = Task {
                await previous?.value
                try Task.checkCancellation()
                return try await self.session.translate(text).targetText
            }
            tail = Task { _ = try? await task.value }
            return task
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

/// 設定画面で翻訳の言語データの有無を出すために使う。
public enum TranslationReadiness {
    public static func status(source: SourceLanguage) async -> LanguageAvailability.Status {
        await LanguageAvailability().status(from: source.translationLanguage, to: targetLanguage)
    }
}
