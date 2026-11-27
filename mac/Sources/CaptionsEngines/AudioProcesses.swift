import AppKit
import CoreAudio
import Foundation

/// 音声のクライアントになっているアプリ。ヘルパーのプロセスはアプリにまとめてある。
public struct AudioProcess: Sendable, Hashable {
    public let bundleID: String
    public let name: String
    public let objectID: AudioObjectID
}

public enum AudioProcesses {
    /// アプリの音声を別のプロセスが出すもの。`tapBundleIDs`で選んだアプリに加える。
    private static let audioHelpers: [String: [String]] = [
        "com.apple.Safari": ["com.apple.WebKit.GPU"]
    ]

    /// 今音声のクライアントになっているアプリを返す。`com.google.Chrome.helper`のようなヘルパーは、
    /// `bundleID`が前方一致するアプリ（一覧の中か、起動中の通常のアプリ）にまとめる。
    public static func list() -> [AudioProcess] {
        let objectIDs: [AudioObjectID] =
            CoreAudioProperty.array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
            ?? []
        let clients: [(bundleID: String, objectID: AudioObjectID, pid: pid_t?)] = objectIDs.compactMap { id in
            guard let bundleID = CoreAudioProperty.string(id, kAudioProcessPropertyBundleID), !bundleID.isEmpty
            else { return nil }
            return (bundleID, id, CoreAudioProperty.value(id, kAudioProcessPropertyPID, pid_t(0)))
        }

        let running = NSWorkspace.shared.runningApplications
        let apps = running.filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier)
        let candidates = Set(clients.map(\.bundleID) + apps)

        var result: [String: AudioProcess] = [:]
        // 短いIDから見て、アプリ本体のプロセスがあればそれを`objectID`にする。
        for client in clients.sorted(by: { $0.bundleID.count < $1.bundleID.count }) {
            let app = owner(of: client.bundleID, among: candidates)
            if result[app] != nil { continue }
            let name =
                running.first { $0.bundleIdentifier == app }?.localizedName
                ?? client.pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
                ?? app
            result[app] = AudioProcess(bundleID: app, name: name, objectID: client.objectID)
        }
        return result.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// `bundleID`が`<候補>.`で始まる候補のうち最も短いものを返す。なければ`bundleID`自身を返す。
    static func owner(of bundleID: String, among candidates: Set<String>) -> String {
        candidates
            .filter { bundleID.hasPrefix($0 + ".") }
            .min { $0.count < $1.count } ?? bundleID
    }

    /// 選んだアプリと、そのアプリの音声を出すプロセスの`bundleID`を返す。起動中かどうかには依らない。
    public static func tapBundleIDs(for appBundleID: String) -> [String] {
        [appBundleID] + (audioHelpers[appBundleID] ?? [])
    }
}

/// Core Audioのプロパティを読む小さな補助。
enum CoreAudioProperty {
    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
        var addr = address(selector)
        var v = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &v)
        return status == noErr ? v : nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var v: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &v)
        guard status == noErr, let v else { return nil }
        return v.takeRetainedValue() as String
    }

    static func array<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [T]? {
        var addr = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr else { return nil }
        let count = Int(size) / MemoryLayout<T>.stride
        if count == 0 { return [] }
        let buffer = UnsafeMutablePointer<T>.allocate(capacity: count)
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, buffer) == noErr else { return nil }
        return Array(UnsafeBufferPointer(start: buffer, count: Int(size) / MemoryLayout<T>.stride))
    }
}
