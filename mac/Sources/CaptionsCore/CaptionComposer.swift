import Foundation

public struct ComposerTick: Sendable, Equatable {
    public var payload: CaptionPayload?
    public var requestFlush: Bool
}

/// 確定した字幕と途中の字幕を組み立て、送る頻度と無音の扱いを決める。時刻は呼び出し側が渡す。
public struct CaptionComposer: Sendable {
    private var finals: [String] = []
    private var partial: String = ""
    private var lastAudio: TimeInterval?
    private var lastEmitTime: TimeInterval?
    private var lastEmitted: CaptionPayload?
    private var flushRequested = false
    private var cleared = false

    public init() {}

    public var current: CaptionPayload {
        CaptionPayload(final: finals, partial: partial)
    }

    public mutating func audioArrived(at time: TimeInterval) {
        lastAudio = time
        flushRequested = false
        cleared = false
    }

    public mutating func setPartial(_ text: String) {
        partial = text
    }

    public mutating func commitFinal(_ text: String) {
        partial = ""
        guard !text.isEmpty else { return }
        finals.append(text)
        trimFinals()
    }

    public mutating func reset() {
        finals = []
        partial = ""
        lastAudio = nil
        lastEmitTime = nil
        flushRequested = false
        cleared = false
    }

    public mutating func tick(now: TimeInterval) -> ComposerTick {
        var requestFlush = false
        if let lastAudio {
            let silence = now - lastAudio
            if silence >= Tuning.silenceClearAfter {
                if !cleared {
                    finals = []
                    partial = ""
                    cleared = true
                }
            } else if silence >= Tuning.silenceCommitAfter, !partial.isEmpty, !flushRequested {
                flushRequested = true
                requestFlush = true
            }
        }

        var payload: CaptionPayload?
        let snapshot = current
        let changed = snapshot != (lastEmitted ?? .empty)
        let due = lastEmitTime.map { now - $0 >= Tuning.emitInterval } ?? true
        if changed, due {
            payload = snapshot
            lastEmitted = snapshot
            lastEmitTime = now
        }
        return ComposerTick(payload: payload, requestFlush: requestFlush)
    }

    private mutating func trimFinals() {
        if finals.count > Tuning.finalsKept {
            finals.removeFirst(finals.count - Tuning.finalsKept)
        }
        while finals.count > 1, finals.reduce(0, { $0 + $1.count }) > Tuning.finalsMaxChars {
            finals.removeFirst()
        }
        if let only = finals.first, finals.count == 1, only.count > Tuning.finalsMaxChars {
            finals[0] = String(only.suffix(Tuning.finalsMaxChars))
        }
    }
}
