import Foundation

/// `tailscale serve`がこのアプリのポートに転送しているかを調べ、設定するコマンドを作る。
enum TailscaleServe {
    static let cliPath = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"

    enum Status: Equatable {
        case configured
        case notConfigured
        /// CLIを起動できないか、失敗したか、出力を読めなかった。
        case unknown
    }

    /// `serve status --json`の`Web.*.Handlers.*.Proxy`に`http://127.0.0.1:<port>`があれば`.configured`を返す。
    static func status(port: UInt16) async -> Status {
        guard let output = await run([cliPath, "serve", "status", "--json"]),
            let json = try? JSONSerialization.jsonObject(with: output) as? [String: Any]
        else { return .unknown }
        // 設定がないときは`{}`が返り、`Web`がない。
        guard let web = json["Web"] as? [String: Any] else { return .notConfigured }
        let targets: Set<String> = ["http://127.0.0.1:\(port)", "127.0.0.1:\(port)"]
        for site in web.values {
            guard let handlers = (site as? [String: Any])?["Handlers"] as? [String: Any] else { continue }
            for handler in handlers.values {
                if let proxy = (handler as? [String: Any])?["Proxy"] as? String, targets.contains(proxy) {
                    return .configured
                }
            }
        }
        return .notConfigured
    }

    static func command(port: UInt16) -> String {
        "\(cliPath) serve --bg --https=443 http://127.0.0.1:\(port)"
    }

    /// コマンドを実行して標準出力を返す。起動できないか0以外で終わったら nil を返す。
    /// パイプが詰まって子プロセスが終われなくならないように、終了を待つ前に出力を最後まで読む。
    private static func run(_ arguments: [String]) async -> Data? {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: arguments[0])
            process.arguments = Array(arguments.dropFirst())
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return nil
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : nil
        }.value
    }
}
