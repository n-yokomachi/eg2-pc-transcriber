import Foundation

/// このMacのTailscaleのホスト名を調べる。G2のアプリはこのホスト名の`wss://`につなぐ。
enum TailscaleHost {
    /// `status --json`の`Self.DNSName`から末尾のドットを除いて返す。CLIを起動できないか、名前がなければ nil を返す。
    static func current() async -> String? {
        guard let output = await TailscaleServe.run([TailscaleServe.cliPath, "status", "--json"]) else { return nil }
        return dnsName(fromStatusJSON: output)
    }

    static func dnsName(fromStatusJSON data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let name = (json["Self"] as? [String: Any])?["DNSName"] as? String
        else { return nil }
        let host = name.hasSuffix(".") ? String(name.dropLast()) : name
        return host.isEmpty ? nil : host
    }
}
