import Foundation

/// `tailscale serve`がこのアプリのポートに転送しているかを調べ、設定するコマンドを作る。
enum TailscaleServe {
    static let cliPath = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"

    /// `serve status --json`の`Web.*.Handlers.*.Proxy`に`http://127.0.0.1:<port>`があれば true を返す。
    static func status(port: UInt16) async -> Bool {
        guard let output = await run([cliPath, "serve", "status", "--json"]),
            let json = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
            let web = json["Web"] as? [String: Any]
        else { return false }
        let targets: Set<String> = ["http://127.0.0.1:\(port)", "127.0.0.1:\(port)"]
        for site in web.values {
            guard let handlers = (site as? [String: Any])?["Handlers"] as? [String: Any] else { continue }
            for handler in handlers.values {
                if let proxy = (handler as? [String: Any])?["Proxy"] as? String, targets.contains(proxy) {
                    return true
                }
            }
        }
        return false
    }

    static func command(port: UInt16) -> String {
        "\(cliPath) serve --bg --https=443 http://127.0.0.1:\(port)"
    }

    /// コマンドを実行して標準出力を返す。起動できないか0以外で終わったら nil を返す。
    private static func run(_ arguments: [String]) async -> Data? {
        await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: arguments[0])
            process.arguments = Array(arguments.dropFirst())
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { p in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                cont.resume(returning: p.terminationStatus == 0 ? data : nil)
            }
            do {
                try process.run()
            } catch {
                cont.resume(returning: nil)
            }
        }
    }
}
