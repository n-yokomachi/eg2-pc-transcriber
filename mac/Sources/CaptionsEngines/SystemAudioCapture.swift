import AVFAudio
import AudioToolbox
import CaptionsCore
import CoreAudio
import Foundation
import os

public enum SystemAudioCaptureError: Error {
    case alreadyStarted
    case formatUnavailable
    case coreAudio(operation: String, status: OSStatus)
}

/// Core Audioのprocess tapでシステム音声を取る。tapと集約デバイスと状態は`queue`の上でだけ触る。
/// 既定の出力デバイスかtapの形式が変わったら、tapと集約デバイスを作り直してストリームを続ける。
public final class SystemAudioCapture: @unchecked Sendable {
    public typealias Item = (chunk: AudioChunk, at: TimeInterval)

    private let target: CaptureTarget
    private let queue = DispatchQueue(label: "com.yokomachi.g2captions.capture")
    private let log = Logger(subsystem: "com.yokomachi.g2captions", category: "capture")

    // ここから下は`queue`の上でだけ読み書きする。
    private var continuation: AsyncStream<Item>.Continuation?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var listener: AudioObjectPropertyListenerBlock?
    private var listensToTap = false

    public init(target: CaptureTarget) {
        self.target = target
    }

    deinit {
        tearDown()
    }

    public func start() throws -> AsyncStream<Item> {
        try queue.sync {
            guard continuation == nil else { throw SystemAudioCaptureError.alreadyStarted }
            let (stream, continuation) = AsyncStream<Item>.makeStream(bufferingPolicy: .unbounded)
            do {
                try build(continuation)
            } catch {
                tearDown()
                throw error
            }
            self.continuation = continuation
            addListeners()
            log.info("capture started")
            return stream
        }
    }

    /// リスナーを外し、tapと集約デバイスを壊してストリームを終える。何度呼んでもよい。
    public func stop() {
        queue.sync {
            guard let continuation else { return }
            removeListeners()
            tearDown()
            self.continuation = nil
            continuation.finish()
            log.info("capture stopped")
        }
    }

    // MARK: - queueの上で呼ぶ

    private func makeTapDescription() -> CATapDescription {
        let description: CATapDescription
        switch target {
        case .allAudio:
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        case .app(let bundleID):
            description = CATapDescription(stereoMixdownOfProcesses: [])
            description.bundleIDs = AudioProcesses.tapBundleIDs(for: bundleID)
            description.isProcessRestoreEnabled = true
        }
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        return description
    }

    private func build(_ continuation: AsyncStream<Item>.Continuation) throws {
        let description = makeTapDescription()
        try check("create tap", AudioHardwareCreateProcessTap(description, &tapID))

        guard
            var asbd = CoreAudioProperty.value(tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription()),
            let format = AVAudioFormat(streamDescription: &asbd)
        else { throw SystemAudioCaptureError.formatUnavailable }

        guard
            let outputDevice = CoreAudioProperty.value(
                AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
                AudioDeviceID(kAudioObjectUnknown)),
            let outputUID = CoreAudioProperty.string(outputDevice, kAudioDevicePropertyDeviceUID)
        else { throw SystemAudioCaptureError.coreAudio(operation: "default output device", status: -1) }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "G2 Captions Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]
            ],
        ]
        try check("create aggregate", AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID))

        // IOProcは実時間のスレッドで呼ばれる。`queue`の状態には触れず、コピーしたバッファを流すだけにする。
        try check(
            "create ioproc",
            AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { _, input, _, _, _ in
                guard let buffer = Self.copy(input, format: format) else { return }
                continuation.yield((AudioChunk(buffer: buffer), ProcessInfo.processInfo.systemUptime))
            })
        try check("start device", AudioDeviceStart(aggregateID, procID))
    }

    /// IOProcに渡されたバッファを`format`の新しいバッファにコピーする。
    private static func copy(_ input: UnsafePointer<AudioBufferList>, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = source.first, first.mDataByteSize > 0 else { return nil }
        let bytesPerFrame = format.streamDescription.pointee.mBytesPerFrame
        guard bytesPerFrame > 0 else { return nil }
        let frames = first.mDataByteSize / bytesPerFrame
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        let destination = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        guard destination.count == source.count else { return nil }
        // 作ったばかりのバッファの`mDataByteSize`は0なので、容量から大きさを決める。
        let capacityBytes = frames * bytesPerFrame
        for i in 0..<source.count {
            guard let from = source[i].mData, let to = destination[i].mData else { return nil }
            memcpy(to, from, Int(min(source[i].mDataByteSize, capacityBytes)))
        }
        buffer.frameLength = frames
        return buffer
    }

    private func tearDown() {
        if aggregateID != kAudioObjectUnknown, let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private func rebuild() {
        guard let continuation else { return }
        removeTapListener()
        tearDown()
        do {
            try build(continuation)
            addTapListener()
            log.info("capture rebuilt")
        } catch {
            // 次の変化の通知でもう一度作る。ストリームは終えない。
            tearDown()
            log.error("capture rebuild failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - リスナー

    private static let defaultOutputAddress = CoreAudioProperty.address(kAudioHardwarePropertyDefaultOutputDevice)
    private static let tapFormatAddress = CoreAudioProperty.address(kAudioTapPropertyFormat)

    private func addListeners() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.rebuild() }
        listener = block
        var address = Self.defaultOutputAddress
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        addTapListener()
    }

    private func addTapListener() {
        guard let listener, tapID != kAudioObjectUnknown else { return }
        var address = Self.tapFormatAddress
        listensToTap = AudioObjectAddPropertyListenerBlock(tapID, &address, queue, listener) == noErr
    }

    private func removeTapListener() {
        guard let listener, listensToTap else { return }
        var address = Self.tapFormatAddress
        AudioObjectRemovePropertyListenerBlock(tapID, &address, queue, listener)
        listensToTap = false
    }

    private func removeListeners() {
        guard let listener else { return }
        removeTapListener()
        var address = Self.defaultOutputAddress
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
        self.listener = nil
    }

    private func check(_ operation: String, _ status: OSStatus) throws {
        guard status == noErr else { throw SystemAudioCaptureError.coreAudio(operation: operation, status: status) }
    }
}
