import Foundation
import Testing

@testable import G2Captions

struct TailscaleHostTests {
    private func host(_ json: String) -> String? {
        TailscaleHost.dnsName(fromStatusJSON: Data(json.utf8))
    }

    @Test func dropsTheTrailingDotOfSelfDNSName() {
        #expect(host(#"{"Self":{"DNSName":"my-mac.tailXXXX.ts.net.","HostName":"my-mac"}}"#) == "my-mac.tailXXXX.ts.net")
    }

    @Test func keepsANameWithoutTrailingDot() {
        #expect(host(#"{"Self":{"DNSName":"my-mac.tailXXXX.ts.net"}}"#) == "my-mac.tailXXXX.ts.net")
    }

    @Test func returnsNilWhenTheNameIsMissingOrEmpty() {
        #expect(host(#"{"BackendState":"Stopped"}"#) == nil)
        #expect(host(#"{"Self":{}}"#) == nil)
        #expect(host(#"{"Self":{"DNSName":""}}"#) == nil)
        #expect(host(#"{"Self":{"DNSName":"."}}"#) == nil)
        #expect(host(#"{"Self":{"DNSName":1}}"#) == nil)
        #expect(host("not json") == nil)
        #expect(host("[]") == nil)
    }
}
