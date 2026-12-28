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

    func testPresetURLs() {
        let nut = CloudDrivePreset.preset(id: "jianguoyun")
        XCTAssertEqual(nut.resolvedURL(serverText: "", username: "a@b.com")?.absoluteString,
                       "https://dav.jianguoyun.com/dav/")
        let nc = CloudDrivePreset.preset(id: "nextcloud")
        XCTAssertEqual(nc.resolvedURL(serverText: "cloud.example.com", username: "chen hao")?.absoluteString,
                       "https://cloud.example.com/remote.php/dav/files/chen%20hao/")
        let alist = CloudDrivePreset.preset(id: "alist")
        XCTAssertEqual(alist.resolvedURL(serverText: "https://a.example.com/", username: "u")?.absoluteString,
                       "https://a.example.com/dav/")
        XCTAssertEqual(CloudDrivePreset.preset(id: "aliyundrive").support, .bridge)
        XCTAssertEqual(CloudDrivePreset.preset(id: "onedrive").support, .bridge)
    }

    func testNormalizedRoots() {
        XCTAssertEqual(CloudAccount.normalizedRoots(["music", "music/rock/", "podcast/"]),
                       ["music/", "podcast/"])
        XCTAssertEqual(CloudAccount.normalizedRoots(["", "music/"]), [""])
        XCTAssertEqual(CloudAccount.normalizedRoots(["/a/", "a/"]), ["a/"])
    }

    func testLegacySourceID() {
        let legacy = CloudAccount(id: "primary", presetID: "generic", name: "云盘",
                                  baseURLString: "https://dav.example.com/", username: "u")
        XCTAssertEqual(legacy.sourceID, "webdav")
        XCTAssertEqual(legacy.credentialKey, "primary-webdav")
        let other = CloudAccount(id: "abc", presetID: "alist", name: "AList",
                                 baseURLString: "https://a.example.com/dav/", username: "u")
        XCTAssertEqual(other.sourceID, "webdav:abc")
    }

    func testIndexFilter() {
        let tracks = [
            Track(sourceID: "webdav:x", sourceTrackID: "a.mp3", title: "晴天",
                  artist: "周杰伦", album: "叶惠美"),
            Track(sourceID: "webdav:x", sourceTrackID: "b.mp3", title: "夜曲",
                  artist: "周杰伦", album: "十一月的萧邦"),
        ]
        XCTAssertEqual(WebDAVMusicSource.filterIndex(tracks, query: "晴天").count, 1)
        XCTAssertEqual(WebDAVMusicSource.filterIndex(tracks, query: "周杰伦").count, 2)
        XCTAssertEqual(WebDAVMusicSource.filterIndex(tracks, query: "萧邦").count, 1)
    }

    func testAudioExtensions() {
        XCTAssertTrue(WebDAVMusicSource.isAudio("a.FLAC"))
        XCTAssertFalse(WebDAVMusicSource.isAudio("cover.jpg"))
    }
}

final class NativeCloudTests: XCTestCase {
    func testNativePresets() {
        for id in ["aliyun-direct", "baidu-direct", "quark-direct",
                   "pan115-direct", "guangya-direct", "pan123-direct"] {
            let preset = CloudDrivePreset.preset(id: id)
            XCTAssertEqual(preset.support, .native, id)
            XCTAssertTrue(preset.isNative, id)
            XCTAssertNotNil(NativeCloudProvider(presetID: id), id)
        }
        XCTAssertNil(NativeCloudProvider(presetID: "jianguoyun"))
        // 旧桥接预设保留，旧账号不受影响
        XCTAssertEqual(CloudDrivePreset.preset(id: "aliyundrive").support, .bridge)
    }

    func testNativeAccountIDs() {
        let account = CloudAccount(id: "abc", presetID: "quark-direct",
                                   name: "夸克", baseURLString: "",
                                   username: "夸克网盘（直连）")
        XCTAssertTrue(account.isNative)
        XCTAssertEqual(account.sourceID, "cloud:abc")
        XCTAssertEqual(account.credentialKey, "cloud-abc")
    }

    func testNativeRootsNormalization() {
        XCTAssertEqual(CloudAccount.normalizedNativeRoots(["fid1", "fid1", "fid2"]),
                       ["fid1", "fid2"])
        XCTAssertEqual(CloudAccount.normalizedNativeRoots(["", "fid1"]), [""])
    }

    func testNativeRefRoundTrip() {
        let ref = NativeCloudRef(fileID: "123", parentID: "456",
                                 name: "周杰伦 - 晴天.flac", extraID: "pick")
        XCTAssertEqual(NativeCloudRef.decode(ref.encoded), ref)
        XCTAssertNil(NativeCloudRef.decode("not-base64-json"))
    }
}
