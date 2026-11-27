import Foundation

public enum Tuning {
    /// 字幕をスマホに送る最短の間隔（秒）
    public static let emitInterval: TimeInterval = 0.4
    /// 途中の文を訳し直す最短の間隔（秒）
    public static let partialRetranslateInterval: TimeInterval = 0.8
    /// 音声が届かないか無音が続くときに途中の文を確定扱いにするまでの時間（秒）
    public static let silenceCommitAfter: TimeInterval = 2.0
    /// 音声が届かないか無音が続くときに字幕を消すまでの時間（秒）
    public static let silenceClearAfter: TimeInterval = 8.0
    /// これより小さい振幅の音声の区切りを無音として扱う
    public static let silencePeakThreshold: Float = 0.001
    /// スマホに送る確定した字幕の件数
    public static let finalsKept: Int = 4
    /// スマホに送る確定した字幕の合計の上限（文字数）
    public static let finalsMaxChars: Int = 300
    /// setSettings と setPaused をまとめる間隔（秒）
    public static let controlDebounce: TimeInterval = 0.3
    /// 接続してから hello が届くまでの待ち時間（秒）
    public static let helloTimeout: TimeInterval = 3
    /// 同時に接続できる認証済みの数
    public static let maxConnections: Int = 4
    /// 同時に保てる認証前の接続の数
    public static let maxPendingConnections: Int = 4
    /// 受け取るメッセージの大きさの上限（バイト）
    public static let maxMessageBytes: Int = 4096
    /// 待ち受けのポート
    public static let defaultPort: UInt16 = 8790
}
