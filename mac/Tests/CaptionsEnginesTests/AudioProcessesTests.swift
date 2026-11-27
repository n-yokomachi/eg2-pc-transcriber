import AVFAudio
import CaptionsCore
import Foundation
import Testing

@testable import CaptionsEngines

private let manual = ProcessInfo.processInfo.environment["G2C_MANUAL"] == "1"

@Suite(.serialized) struct AudioProcessesTests {
    @Test func listHasUniqueBundleIDs() {
        let ids = AudioProcesses.list().map(\.bundleID)
        #expect(Set(ids).count == ids.count)
        #expect(!ids.contains(""))
    }

    @Test func safariIncludesWebKitGPU() {
        let ids = AudioProcesses.tapBundleIDs(for: "com.apple.Safari")
        #expect(ids.contains("com.apple.Safari"))
        #expect(ids.contains("com.apple.WebKit.GPU"))
    }

    @Test func zoomIncludesItself() {
        #expect(AudioProcesses.tapBundleIDs(for: "us.zoom.xos").contains("us.zoom.xos"))
    }

    @Test(.enabled(if: manual))
    func allAudioCapturesAfplay() async throws {
        let peak = try await peakWhilePlaying(target: .allAudio)
        #expect(peak > 0.01)
    }

    @Test(.enabled(if: manual))
    func appTargetExcludesOtherProcesses() async throws {
        let peak = try await peakWhilePlaying(target: .app(bundleID: "com.apple.Music"))
        #expect(peak <= 0.001)
    }
}

/// `target`で取りながら`say`の音声を`afplay`で3秒鳴らし、届いた音声の絶対値の最大を返す。
private func peakWhilePlaying(target: CaptureTarget) async throws -> Float {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("AudioProcessesTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("speech.aiff")
    #expect(
        try run(
            "/usr/bin/say",
            ["-o", url.path, "This is a test of the system audio capture. It keeps talking for a while."])
            == 0)

    let capture = SystemAudioCapture(target: target)
    let stream = try capture.start()
    let reading = Task {
        var peak: Float = 0
        for await item in stream { peak = max(peak, absolutePeak(item.chunk.buffer)) }
        return peak
    }

    let player = Process()
    player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    player.arguments = ["-t", "3", url.path]
    try player.run()
    player.waitUntilExit()

    capture.stop()
    return await reading.value
}

private func absolutePeak(_ buffer: AVAudioPCMBuffer) -> Float {
    var peak: Float = 0
    for audioBuffer in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
        guard let data = audioBuffer.mData else { continue }
        let count = Int(audioBuffer.mDataByteSize) / MemoryLayout<Float>.size
        let samples = data.bindMemory(to: Float.self, capacity: count)
        for i in 0..<count { peak = max(peak, abs(samples[i])) }
    }
    return peak
}

private func run(_ path: String, _ arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}
