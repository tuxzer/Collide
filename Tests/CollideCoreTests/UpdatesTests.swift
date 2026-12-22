import XCTest
@testable import CollideCore

final class UpdatesTests: XCTestCase {
    func testVersionsCompareByNumberNotText() throws {
        let v = { try XCTUnwrap(AppVersion($0)) }
        XCTAssertLessThan(try v("1.9.0"), try v("1.10.0"))
        XCTAssertLessThan(try v("1.4.2"), try v("v1.5"))
        XCTAssertEqual(try v("1.5"), try v("v1.5.0"))
        XCTAssertFalse(try v("1.5.0") < v("1.5"))
    }

    func testOddVersionsAreRejected() {
        for bad in ["", "v", "1.", "1..2", "1.5.0-beta", "latest", "-1.0"] {
            XCTAssertNil(AppVersion(bad), bad)
        }
    }

    private func release(tag: String, asset: String) -> AppRelease? {
        AppRelease(json: Data("""
        {"tag_name":"\(tag)","draft":false,"assets":[
          {"name":"notes.txt","browser_download_url":"https://example.com/notes.txt"},
          {"name":"\(asset)","browser_download_url":"https://example.com/\(asset)"}]}
        """.utf8))
    }

    func testPicksTheZipForTheRelease() {
        let r = release(tag: "v1.5.0", asset: "Collide-1.5.0.zip")
        XCTAssertEqual(r?.version, AppVersion("1.5.0"))
        XCTAssertEqual(r?.download.absoluteString, "https://example.com/Collide-1.5.0.zip")
    }

    func testNoReleaseWithoutItsZip() {
        XCTAssertNil(release(tag: "v1.5.0", asset: "Collide-1.4.0.zip"))
        XCTAssertNil(AppRelease(json: Data(#"{"message":"Not Found"}"#.utf8)))
    }
}
