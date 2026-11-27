import AVFAudio
import Accelerate
import AudioToolbox
import CaptionsCore
import CoreAudio
import Foundation
import os

public enum SystemAudioCaptureError: Error {
    case alreadyStarted
    case formatUnavailable
    case defaultOutputUnavailable
    case coreAudio(operation: String, status: OSStatus)
}

/// Core Audioのprocess tapでシステム音声を取る。tapと集約デバイスと状態は`queue`の上でだけ触る。
/// 既定の出力デバイスかtapの形式が変わったら、tapと集約デバイスを作り直してストリームを続ける。
public final class SystemAudioCapture: @unchecked Sendable {
    public typealias Item = (chunk: AudioChunk, at: TimeInterval)

    /// 作り直しに失敗したときにやり直す間隔と回数。
    private static let rebuildRetryInterval: TimeInterval = 0.5
    private static let rebuildRetries = 3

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
    /// 変化の通知と`stop()`のたびに進める。古い通知から予約したやり直しを捨てるのに使う。
    private var rebuildGeneration = 0

    public init(target: CaptureTarget) {
        self.target = target
    }

    deinit {
        // 残っている参照はリスナーの弱い参照だけなので、`queue`を通さずに片付ける。
        removeListeners()
        tearDown()
        continuation?.finish()
    }

    public func start() throws -> AsyncStream<Item> {
        try queue.sync {
            guard continuation == nil else { throw SystemAudioCaptureError.alreadyStarted }
            let (stream, continuation) = AsyncStream<Item>.makeStream(bufferingPolicy: .unbounded)
            do {
                try build(continuation)
                try addListeners()
            } catch {
                removeListeners()
                tearDown()
                throw error
            }
            self.continuation = continuation
            log.info("capture started")
            return stream
        }
    }

    /// リスナーを外し、tapと集約デバイスを壊してストリームを終える。何度呼んでもよい。
    public func stop() {
        queue.sync {
            guard let continuation else { return }
            rebuildGeneration += 1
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
            outputDevice != kAudioObjectUnknown,
            let outputUID = CoreAudioProperty.string(outputDevice, kAudioDevicePropertyDeviceUID)
        else { throw SystemAudioCaptureError.defaultOutputUnavailable }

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
                let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
                guard let buffer = Self.copyTap(from: list, format: format) else { return }
                let isSilent = Self.peak(of: buffer) < Tuning.silencePeakThreshold
                continuation.yield((AudioChunk(buffer: buffer, isSilent: isSilent), ProcessInfo.processInfo.systemUptime))
            })
        try check("start device", AudioDeviceStart(aggregateID, procID))
    }

    /// 集約デバイスの入力からtapの音声を`format`の新しいバッファにコピーする。
    ///
    /// 主のサブデバイスに入力（AirPodsのマイクなど）があると、入力にはサブデバイスのストリームが先に、
    /// tapのストリームが後に並ぶ。そこで末尾からtapの本数を取り、各本のチャンネル数と大きさが
    /// `format`と合うときだけコピーする。
    static func copyTap(from list: UnsafeMutableAudioBufferListPointer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let channels = format.channelCount
        let tapBuffers = format.isInterleaved ? 1 : Int(channels)
        let channelsPerBuffer = format.isInterleaved ? channels : 1
        let bytesPerFrame = format.streamDescription.pointee.mBytesPerFrame
        guard tapBuffers > 0, bytesPerFrame > 0, list.count >= tapBuffers else { return nil }

        let first = list.count - tapBuffers
        let byteSize = list[first].mDataByteSize
        guard byteSize > 0, byteSize % bytesPerFrame == 0 else { return nil }
        for i in first..<list.count {
            guard list[i].mNumberChannels == channelsPerBuffer, list[i].mDataByteSize == byteSize,
                list[i].mData != nil
            else { return nil }
        }

        let frames = byteSize / bytesPerFrame
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        let destination = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        guard destination.count == tapBuffers else { return nil }
        // 作ったばかりのバッファの`mDataByteSize`は0なので、大きさは入力の側から決める。
        for i in 0..<tapBuffers {
            guard let from = list[first + i].mData, let to = destination[i].mData else { return nil }
            memcpy(to, from, Int(byteSize))
        }
        buffer.frameLength = frames
        return buffer
    }

    /// 全チャンネルの振幅の絶対値の最大。Float32以外の形式は無音と見なさないように`.infinity`を返す。
    static func peak(of buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData else { return .infinity }
        let format = buffer.format
        let frames = vDSP_Length(buffer.frameLength)
        let channels = Int(format.channelCount)
        let planes = format.isInterleaved ? 1 : channels
        let samplesPerPlane = format.isInterleaved ? frames * vDSP_Length(channels) : frames
        var peak: Float = 0
        for i in 0..<planes {
            var planePeak: Float = 0
            vDSP_maxmgv(data[i], 1, &planePeak, samplesPerPlane)
            peak = max(peak, planePeak)
        }
        return peak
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

    private func deviceChanged() {
        rebuildGeneration += 1
        rebuild(generation: rebuildGeneration, retriesLeft: Self.rebuildRetries)
    }

    private func rebuild(generation: Int, retriesLeft: Int) {
        guard let continuation, generation == rebuildGeneration else { return }
        removeTapListener()
        tearDown()
        do {
            try build(continuation)
            addTapListener()
            log.info("capture rebuilt")
        } catch {
            tearDown()
            log.error("capture rebuild failed: \(String(describing: error), privacy: .public)")
            // ストリームは終えずに少し待ってやり直す。尽きたら次の変化の通知を待つ。
            guard retriesLeft > 0 else { return }
            queue.asyncAfter(deadline: .now() + Self.rebuildRetryInterval) { [weak self] in
                self?.rebuild(generation: generation, retriesLeft: retriesLeft - 1)
            }
        }
    }

    // MARK: - リスナー

    private static let defaultOutputAddress = CoreAudioProperty.address(kAudioHardwarePropertyDefaultOutputDevice)
    private static let tapFormatAddress = CoreAudioProperty.address(kAudioTapPropertyFormat)

    private func addListeners() throws {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.deviceChanged() }
        var address = Self.defaultOutputAddress
        try check(
            "add default output listener",
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block))
        listener = block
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
