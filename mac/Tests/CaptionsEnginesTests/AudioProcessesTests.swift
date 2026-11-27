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

    @Test func helperGroupsUnderApp() {
        let candidates: Set = ["com.google.Chrome", "com.google.Chrome.helper", "com.apple.Safari"]
        #expect(AudioProcesses.owner(of: "com.google.Chrome.helper", among: candidates) == "com.google.Chrome")
        #expect(AudioProcesses.owner(of: "com.google.Chrome", among: candidates) == "com.google.Chrome")
        #expect(AudioProcesses.owner(of: "com.google.ChromeX", among: candidates) == "com.google.ChromeX")
    }

    @Test func copyTapTakesTapStreamAfterMicrophone() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        let frames = 4
        var mic = [Float](repeating: 0.5, count: frames)
        var tap = (0..<frames * 2).map { Float($0) / 10 }
        let copied = try mic.withUnsafeMutableBytes { micBytes in
            try tap.withUnsafeMutableBytes { tapBytes in
                let list = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(list.unsafeMutablePointer) }
                list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(micBytes.count), mData: micBytes.baseAddress)
                list[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(tapBytes.count), mData: tapBytes.baseAddress)
                return try #require(SystemAudioCapture.copyTap(from: list, format: format))
            }
        }
        #expect(copied.frameLength == AVAudioFrameCount(frames))
        let samples = UnsafeBufferPointer(start: try #require(copied.floatChannelData)[0], count: frames * 2)
        #expect(Array(samples) == tap)
    }

    @Test func copyTapRejectsMismatchedStream() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        var mic = [Float](repeating: 0.5, count: 4)
        let copied = mic.withUnsafeMutableBytes { micBytes in
            let list = AudioBufferList.allocate(maximumBuffers: 1)
            defer { free(list.unsafeMutablePointer) }
            list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(micBytes.count), mData: micBytes.baseAddress)
            return SystemAudioCapture.copyTap(from: list, format: format)
        }
        #expect(copied == nil)
    }

    @Test func peakTakesLargestMagnitudeOverAllChannels() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 3))
        buffer.frameLength = 3
        let data = try #require(buffer.floatChannelData)
        for (i, v) in [Float(0.1), 0.2, -0.05].enumerated() { data[0][i] = v }
        for (i, v) in [Float(0), -0.7, 0.3].enumerated() { data[1][i] = v }
        #expect(SystemAudioCapture.peak(of: buffer) == 0.7)
    }

    @Test func peakOfInterleavedZerosIsZero() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        let data = try #require(buffer.floatChannelData)
        for i in 0..<8 { data[0][i] = 0 }
        data[0][7] = -0.002
        #expect(SystemAudioCapture.peak(of: buffer) == 0.002)
        data[0][7] = 0
        #expect(SystemAudioCapture.peak(of: buffer) == 0)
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
    let said = try run(
        "/usr/bin/say", ["-o", url.path, "This is a test of the system audio capture. It keeps talking for a while."])
    try #require(said == 0)

    let capture = SystemAudioCapture(target: target)
    let stream = try capture.start()
    defer { capture.stop() }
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
