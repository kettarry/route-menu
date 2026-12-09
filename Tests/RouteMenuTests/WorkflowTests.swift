import Foundation
import XCTest
@testable import RouteMenu

final class WorkflowTests: XCTestCase {
    func testURLAndHostname() throws {
        XCTAssertEqual(try SiteInput.host(" https://Open.Spotify.com:443/track?id=1#play "), "open.spotify.com")
        XCTAssertEqual(try SiteInput.host("shop.example.com./a"), "shop.example.com")
        for source in ["file:///etc/hosts", "http://u:p@example.com", "127.0.0.1", "bad name.com", "a..com", "-invalid.com"] {
            XCTAssertThrowsError(try SiteInput.host(source))
        }
    }

    func testKvasWildcardsKeepCDNNameAndNFQWSKeepsExact() throws {
        let rows = ["hosts.list", "nfqws/user.list", "nfqws/auto.list", "nfqws/exclude.list"]
            .map { "1\t" + $0 + "\t\n" }.joined()
        let snapshot = try RouterSnapshot(data: Data(rows.utf8))
        let service = ServiceMatch(id: "demo", rules: [DomainRule(host: "audio.example.net", exact: true)], warnings: [])
        let kvas = RulePreview(host: "audio.example.net", service: service, target: .kvas, wildcard: true, snapshot: snapshot)
        XCTAssertEqual(kvas.additions, [DomainRule(host: "audio.example.net", exact: false)])
        XCTAssertEqual(kvas.widened, 1)
        let nfqws = RulePreview(host: "audio.example.net", service: service, target: .exclude, wildcard: true, snapshot: snapshot)
        XCTAssertEqual(nfqws.additions, service.rules)
    }
}
