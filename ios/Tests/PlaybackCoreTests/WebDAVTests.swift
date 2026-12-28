import XCTest
@testable import PlaybackCore

final class WebDAVTests: XCTestCase {
    func testParseMultistatus() {
        let xml = """
        <?xml version="1.0"?>
        <d:multistatus xmlns:d="DAV:">
          <d:response><d:href>/dav/music/</d:href>
            <d:propstat><d:prop><d:displayname>music</d:displayname>
            <d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
          </d:response>
          <d:response><d:href>/dav/music/%E5%91%A8%E6%9D%B0%E5%80%AB%20-%20%E6%99%B4%E5%A4%A9.mp3</d:href>
            <d:propstat><d:prop><d:displayname>周杰伦 - 晴天.mp3</d:displayname>
            <d:getcontentlength>12345</d:getcontentlength>
            <d:resourcetype/></d:prop></d:propstat>
          </d:response>
          <d:response><d:href>/dav/music/sub/</d:href>
            <d:propstat><d:prop><d:displayname>sub</d:displayname>
            <d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
          </d:response>
        </d:multistatus>
        """
        let entries = WebDAVMusicSource.parseMultistatus(
            Data(xml.utf8), basePath: "/dav/", selfPath: "music/")
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].name, "sub")
        XCTAssertTrue(entries[0].isDirectory)
        XCTAssertEqual(entries[1].path, "music/周杰伦 - 晴天.mp3")
        XCTAssertEqual(entries[1].size, 12345)
    }

    func testDigestChallengeAndHeader() {
        let header = #"Digest realm="dav", nonce="abc123", qop="auth", algorithm=MD5"#
        let challenge = WebDAVMusicSource.parseDigestChallenge(header)
        XCTAssertEqual(challenge?["realm"], "dav")
        XCTAssertEqual(challenge?["nonce"], "abc123")
        let auth = WebDAVMusicSource.digestHeader(
            challenge: challenge ?? [:], username: "u", password: "p",
            method: "GET", uri: "/dav/a.mp3")
        XCTAssertTrue(auth?.hasPrefix("Digest ") == true)
        XCTAssertTrue(auth?.contains("qop=auth") == true)
        XCTAssertTrue(auth?.contains("response=") == true)
    }

    func testAudioExtensions() {
        XCTAssertTrue(WebDAVMusicSource.isAudio("a.FLAC"))
        XCTAssertFalse(WebDAVMusicSource.isAudio("cover.jpg"))
    }
}
