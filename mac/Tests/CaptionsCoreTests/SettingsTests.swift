import Foundation
import Testing

@testable import CaptionsCore

@Test func defaultsMatchSpec() {
    let s = AppSettings.makeDefault()
    #expect(s.language == .ja)
    #expect(s.display == .translated)
    #expect(s.captureTarget == .allAudio)
    #expect(s.port == 8790)
    #expect(s.launchAtLogin == false)
    #expect(s.token.count >= 32)
}

@Test func translationOnlyForEnglishTranslated() {
    var s = AppSettings.makeDefault()
    #expect(s.needsTranslation == false)
    s.language = .en
    #expect(s.needsTranslation == true)
    s.display = .original
    #expect(s.needsTranslation == false)
}

@Test func storeRoundTripsAndKeepsToken() {
    let suite = "test.\(UUID())"
    let d = UserDefaults(suiteName: suite)!
    defer { d.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: d)
    let first = store.load()
    #expect(store.load().token == first.token)
    var s = first
    s.language = .en
    s.captureTarget = .app(bundleID: "us.zoom.xos")
    store.save(s)
    #expect(SettingsStore(defaults: d).load() == s)
}

@Test func tokensAreUniqueAndURLSafe() {
    let a = SettingsStore.makeToken()
    let b = SettingsStore.makeToken()
    #expect(a != b)
    #expect(a.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
}

@Test func localesAndTuning() {
    #expect(SourceLanguage.ja.locale.identifier == "ja_JP")
    #expect(SourceLanguage.en.locale.identifier == "en_US")
    #expect(Tuning.maxPendingConnections == 4)
    #expect(Tuning.defaultPort == 8790)
}
