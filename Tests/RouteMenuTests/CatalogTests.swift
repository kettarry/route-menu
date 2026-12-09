import Foundation
import XCTest
@testable import RouteMenu

final class CatalogTests: XCTestCase {
    // Uses GeoSiteList's public wire format, without the network or GitHub.
    private func length(_ value: Int) -> [UInt8] {
        var value = value
        var encoded: [UInt8] = []
        while value >= 128 {
            encoded.append(UInt8(value % 128) | 128)
            value /= 128
        }
        return encoded + [UInt8(value)]
    }

    private func field(_ number: UInt8, _ bytes: [UInt8]) -> [UInt8] {
        [number * 8 + 2] + length(bytes.count) + bytes
    }

    private func entry(_ kind: UInt8, _ name: String, ads: Bool = false) -> [UInt8] {
        let annotation = ads ? field(3, field(1, Array("ads".utf8)) + [16, 1]) : []
        return field(2, [8, kind] + field(2, Array(name.utf8)) + annotation)
    }

    private func site(_ name: String, _ entries: [[UInt8]]) -> [UInt8] {
        field(1, field(1, Array(name.utf8)) + entries.flatMap { $0 })
    }

    private var fixture: Data {
        // The v2fly compiler resolves includes before serialization. The same
        // rule therefore legitimately appears in Spotify and a larger list.
        let spotify = [entry(2, "spotify.com"), entry(3, "cdn.example.net", ads: true),
                       entry(2, "spotify.com"), entry(1, "^cdn[0-9]+"), entry(0, "vendor")]
        return Data(site("SPOTIFY", spotify) + site("CATEGORY-MEDIA", spotify + [entry(2, "music.example")]))
    }

    func testSuffixExactAndAmbiguousSets() throws {
        let index = try CatalogIndex(data: fixture)
        let result = index.search("Open.Spotify.Com.")
        XCTAssertEqual(result.matches.map(\.id), ["spotify", "category-media"])
        XCTAssertEqual(result.matches.first?.rules, [DomainRule(host: "cdn.example.net", exact: true),
                                                    DomainRule(host: "spotify.com", exact: false)])
        XCTAssertFalse(try XCTUnwrap(result.matches.first).warnings.isEmpty)
        XCTAssertEqual(index.search("cdn.example.net").matches.first?.id, "spotify")
        XCTAssertTrue(index.search("sub.cdn.example.net").matches.isEmpty)
        XCTAssertTrue(index.search("evilspotify.com").matches.isEmpty)
        XCTAssertNotNil(index.search("unknown.example").notice)
    }

    func testSingleLabelRulesDoNotSelectEveryDomainUnderTheTLD() throws {
        let data = Data(site("DEMO-!CN", [entry(2, "com"), entry(3, "internal"), entry(2, "service.com")]))
        let index = try CatalogIndex(data: data)
        let service = try XCTUnwrap(index.search("app.service.com").matches.first)
        XCTAssertEqual(service.id, "demo-!cn")
        XCTAssertEqual(service.rules, [DomainRule(host: "service.com", exact: false)])
        XCTAssertTrue(service.warnings.contains(where: { $0.contains("одноуровневых") && $0.contains("2") }))
        XCTAssertTrue(index.search("unrelated.com").matches.isEmpty)
        XCTAssertTrue(index.search("internal").matches.isEmpty)
        XCTAssertThrowsError(try CatalogIndex(data: Data(site("DEMO?NAME", [entry(2, "service.com")]))))
    }

    func testRejectsTruncatedOrMalformedCatalog() {
        XCTAssertThrowsError(try CatalogIndex(data: Data(fixture.dropLast())))
        XCTAssertThrowsError(try CatalogIndex(data: Data([0x0a] + [UInt8](repeating: 255, count: 10))))
        XCTAssertThrowsError(try CatalogIndex(data: Data([0])))
    }

    func testFreshCacheAndOfflineFallbackKeepPriorSnapshot() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("dlc.dat")
        let data = fixture
        let online = DomainCatalog(cacheURL: url) { data }
        let downloaded = try await online.lookup("spotify.com")
        XCTAssertNil(downloaded.notice)
        XCTAssertEqual(try Data(contentsOf: url), data)

        let fresh = DomainCatalog(cacheURL: url) { throw URLError(.notConnectedToInternet) }
        let reused = try await fresh.lookup("spotify.com")
        XCTAssertNil(reused.notice)
        XCTAssertEqual(reused.matches.first?.id, "spotify")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)],
                                              ofItemAtPath: url.path)
        let broken = DomainCatalog(cacheURL: url) { Data([0x0a]) }
        let stale = try await broken.lookup("spotify.com")
        XCTAssertNotNil(stale.notice)
        XCTAssertEqual(stale.matches.first?.id, "spotify")
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    func testOfflineWithoutCacheThrowsInsteadOfReturningNoMatches() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let offline = DomainCatalog(cacheURL: url) { throw URLError(.notConnectedToInternet) }
        do {
            _ = try await offline.lookup("spotify.com")
            XCTFail("Без доступного каталога поиск не должен возвращать пустой результат")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }
}
