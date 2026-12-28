import XCTest
@testable import PlaybackCore

final class PlaybackCoreTests: XCTestCase {
    func testQueueAddsCurrentTrackOnce() {
        var queue = PlaybackQueue(tracks: [
            Track(id: "a", title: "A", artist: "X"),
            Track(id: "b", title: "B", artist: "Y")
        ])
        queue.play(Track(id: "c", title: "C", artist: "Z"))
        queue.play(Track(id: "a", title: "A2", artist: "X"))
        XCTAssertEqual(queue.tracks.map(\.id), ["c", "a", "b"])
        XCTAssertEqual(queue.currentTrackID, "a")
    }

    func testSubsonicDecodesArrayAndSingleSongPayload() throws {
        let arrayJSON = Data(#"{"subsonic-response":{"status":"ok","searchResult3":{"song":[{"id":"42","title":"Song","artist":"Artist","album":"Album","duration":187,"coverArt":"cover-1"}]}}}"#.utf8)
        let tracks = try SubsonicMusicSource.decodeSearchResponse(arrayJSON, sourceID: "subsonic")
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].id, "subsonic:42")
        XCTAssertEqual(tracks[0].durationSeconds, 187)
        XCTAssertEqual(tracks[0].coverArtID, "cover-1")

        let singleJSON = Data(#"{"subsonic-response":{"status":"ok","searchResult3":{"song":{"id":"43","title":"Single"}}}}"#.utf8)
        let single = try SubsonicMusicSource.decodeSearchResponse(singleJSON, sourceID: "subsonic")
        XCTAssertEqual(single.map(\.sourceTrackID), ["43"])
    }

    func testSubsonicProviderErrorIsNotTreatedAsEmptyResults() {
        let json = Data(#"{"subsonic-response":{"status":"failed","error":{"code":40,"message":"Wrong username or password"}}}"#.utf8)
        XCTAssertThrowsError(try SubsonicMusicSource.decodeSearchResponse(json, sourceID: "subsonic")) { error in
            XCTAssertEqual(error as? MusicSourceError, .providerError(code: 40, message: "Wrong username or password"))
        }
    }

    func testSubsonicStreamURLUsesTrackIDAndDoesNotExposePassword() async throws {
        let source = try SubsonicMusicSource(
            baseURL: URL(string: "http://127.0.0.1:4040/music")!,
            username: "demo-user",
            password: "do-not-leak-this"
        )
        let track = Track(sourceID: "subsonic", sourceTrackID: "track-7", title: "Song", artist: "Artist")
        let url = try await source.streamURL(for: track)
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).compactMap {
            item in item.value.map { (item.name, $0) }
        })
        XCTAssertEqual(url.path, "/music/rest/stream.view")
        XCTAssertEqual(items["id"], "track-7")
        XCTAssertEqual(items["u"], "demo-user")
        XCTAssertNotNil(items["t"])
        XCTAssertNotNil(items["s"])
        XCTAssertEqual(items["t"]?.count, 32)
        XCTAssertFalse(items["t"]?.contains(":") ?? true)
        XCTAssertFalse(url.absoluteString.contains("do-not-leak-this"))
    }

    func testSubsonicRotatesAuthenticationSaltForEachRequest() async throws {
        let source = try SubsonicMusicSource(
            baseURL: URL(string: "http://127.0.0.1:4040/music")!,
            username: "demo-user",
            password: "password"
        )
        let track = Track(sourceID: "subsonic", sourceTrackID: "track-8", title: "Song", artist: "Artist")
        let firstURL = try await source.streamURL(for: track)
        let secondURL = try await source.streamURL(for: track)
        let firstItems = URLComponents(url: firstURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let secondItems = URLComponents(url: secondURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let firstToken = firstItems.first(where: { $0.name == "t" })?.value
        let secondToken = secondItems.first(where: { $0.name == "t" })?.value

        let firstSalt = firstItems.first(where: { $0.name == "s" })?.value
        let secondSalt = secondItems.first(where: { $0.name == "s" })?.value
        XCTAssertNotNil(firstToken)
        XCTAssertNotNil(secondToken)
        XCTAssertNotNil(firstSalt)
        XCTAssertNotNil(secondSalt)
        XCTAssertNotEqual(firstToken, secondToken)
        XCTAssertNotEqual(firstSalt, secondSalt)
        XCTAssertFalse(firstURL.absoluteString.contains("password"))
        XCTAssertFalse(secondURL.absoluteString.contains("password"))
    }

    func testSubsonicRejectsNonTLSRemoteServer() {
        XCTAssertThrowsError(try SubsonicMusicSource(
            baseURL: URL(string: "http://music.example.com")!,
            username: "user",
            password: "password"
        )) { error in
            XCTAssertEqual(error as? MusicSourceError, .invalidServerURL)
        }
    }

    @MainActor
    func testInterruptionOnlyResumesPlaybackThatWasPlaying() async throws {
        let source = TestMusicSource()
        let engine = TestAudioEngine()
        let player = PlaybackCoordinator(sources: [source], engine: engine)
        let track = Track(sourceID: "test", sourceTrackID: "1", title: "Track", artist: "Artist")

        try await player.play(track)
        await player.handleInterruptionBegan()
        let pausedState = await player.stateMachine.state
        XCTAssertEqual(pausedState, .paused(trackID: track.id))

        await player.handleInterruptionEnded(shouldResume: true)
        let resumedState = await player.stateMachine.state
        XCTAssertEqual(resumedState, .playing(trackID: track.id))
        XCTAssertEqual(engine.pauseCount, 1)
        XCTAssertEqual(engine.resumeCount, 1)
    }

    @MainActor
    func testManualPauseIsNotAutomaticallyResumedAfterInterruption() async throws {
        let source = TestMusicSource()
        let engine = TestAudioEngine()
        let player = PlaybackCoordinator(sources: [source], engine: engine)
        let track = Track(sourceID: "test", sourceTrackID: "2", title: "Track", artist: "Artist")

        try await player.play(track)
        await player.pause()
        await player.handleInterruptionBegan()
        await player.handleInterruptionEnded(shouldResume: true)

        let finalState = await player.stateMachine.state
        XCTAssertEqual(finalState, .paused(trackID: track.id))
        XCTAssertEqual(engine.resumeCount, 0)
    }

    @MainActor
    func testAudioStartupFailureIsNotReportedAsPlaying() async throws {
        let player = PlaybackCoordinator(sources: [TestMusicSource()], engine: FailingAudioEngine())
        let track = Track(sourceID: "test", sourceTrackID: "failed", title: "Broken", artist: "Artist")
        do {
            try await player.play(track)
            XCTFail("A failed audio item must not enter the playing state.")
        } catch {
            XCTAssertTrue(error is AudioPlaybackEngineError)
        }
        let state = await player.stateMachine.state
        XCTAssertEqual(state, .failed(trackID: track.id, reason: .invalidAudioResponse))
    }

    @MainActor
    func testInterruptionDuringResolutionPreventsLatePlayback() async throws {
        let source = SuspendedMusicSource()
        let engine = TestAudioEngine()
        let player = PlaybackCoordinator(sources: [source], engine: engine)
        let track = Track(sourceID: "slow", sourceTrackID: "3", title: "Slow", artist: "Artist")
        let task = Task { try await player.play(track) }

        await source.waitUntilRequested()
        await player.handleInterruptionBegan()
        await source.resume()
        do {
            try await task.value
            XCTFail("The interrupted resolution must not start playback.")
        } catch {
            // Cancellation is expected after the resolver returns.
        }
        let finalState = await player.stateMachine.state
        XCTAssertEqual(finalState, .failed(trackID: track.id, reason: .cancelled))
        XCTAssertEqual(engine.playCount, 0)
    }
    func testSubsonicDecodesAlbumsPlaylistsAndLyrics() throws {
        let albumsJSON = Data(#"{"subsonic-response":{"status":"ok","albumList2":{"album":[{"id":"al1","name":"Album","artist":"Artist","year":2020,"coverArt":"c1","songCount":9}]}}}"#.utf8)
        let albums = try SubsonicMusicSource.decodeAlbumList(albumsJSON, sourceID: "subsonic")
        XCTAssertEqual(albums.first?.title, "Album")
        XCTAssertEqual(albums.first?.songCount, 9)

        let playlistJSON = Data(#"{"subsonic-response":{"status":"ok","playlist":{"entry":[{"id":"1","title":"One","artist":"A"}]}}}"#.utf8)
        let tracks = try SubsonicMusicSource.decodePlaylistTracks(playlistJSON, sourceID: "subsonic")
        XCTAssertEqual(tracks.map(\.title), ["One"])

        let lyricsJSON = Data(#"{"subsonic-response":{"status":"ok","lyricsList":{"structuredLyrics":[{"line":[{"start":1000,"value":"first"},{"start":2500,"value":"second"}]}]}}}"#.utf8)
        let lyrics = SubsonicMusicSource.decodeStructuredLyrics(lyricsJSON)
        XCTAssertEqual(lyrics?.lines.map(\.text), ["first", "second"])
        XCTAssertEqual(lyrics?.lines.last?.time, 2.5)

        // 逐字 cue 保留成增强 LRC 原文，不降行级。
        let cueJSON = Data(#"{"subsonic-response":{"status":"ok","lyricsList":{"structuredLyrics":[{"line":[{"start":1000,"value":"你好世界","cueLine":[{"start":1000,"end":1400,"value":"你"},{"start":1400,"end":1800,"value":"好"},{"start":1800,"end":2200,"value":"世界"}]}]}]}}}"#.utf8)
        let cueLyrics = SubsonicMusicSource.decodeStructuredLyrics(cueJSON)
        XCTAssertEqual(cueLyrics?.rawText,
                       "[00:01.000]你[00:01.400]好[00:01.800]世界[00:02.200]")
        XCTAssertEqual(cueLyrics?.lines.first?.text, "你好世界")
    }

    func testSubsonicAllowsLANButNotPublicHTTP() throws {
        _ = try SubsonicMusicSource(baseURL: URL(string: "http://192.168.1.10:4533")!,
                                    username: "u", password: "p")
        XCTAssertThrowsError(try SubsonicMusicSource(
            baseURL: URL(string: "http://8.8.8.8:4533")!, username: "u", password: "p"))
    }
    @MainActor
    func testMarkFinishedIgnoresStaleIdentity() async throws {
        let player = PlaybackCoordinator(sources: [TestMusicSource()], engine: TestAudioEngine())
        let track = Track(sourceID: "test", sourceTrackID: "9", title: "T", artist: "A")
        try await player.play(track, token: "gen-1", startAt: 0)
        await player.markFinished(trackID: track.id, token: "old-gen")
        var state = await player.stateMachine.state
        XCTAssertEqual(state, .playing(trackID: track.id))
        await player.markFinished(trackID: "other", token: "gen-1")
        state = await player.stateMachine.state
        XCTAssertEqual(state, .playing(trackID: track.id))
        await player.markFinished(trackID: track.id, token: "gen-1")
        state = await player.stateMachine.state
        XCTAssertEqual(state, .idle)
    }

    func testJellyfinAccountIdentityAndLegacyDecode() throws {
        let account = ServerAccount(
            id: "UUID-9", name: "家里", baseURLString: "https://jf.example.com",
            username: "demo", kind: .jellyfin)
        XCTAssertEqual(account.sourceID, "jellyfin:UUID-9")
        XCTAssertTrue(ServerAccount.isServerSourceID(account.sourceID))
        // 旧数据没有 kind 字段，默认 subsonic。
        let legacy = Data(#"[{"id":"primary","name":"旧","baseURLString":"https://a.example.com","username":"u"}]"#.utf8)
        let decoded = try JSONDecoder().decode([ServerAccount].self, from: legacy)
        XCTAssertEqual(decoded.first?.kind, .subsonic)
        XCTAssertEqual(decoded.first?.sourceID, "subsonic")
    }

    func testPlainLyricsAreNotSynced() {
        let lyrics = Lyrics.parseSyncedOrPlain("第一行\n第二行")
        XCTAssertEqual(lyrics?.isSynced, false)
        XCTAssertEqual(lyrics?.lines.map(\.text), ["第一行", "第二行"])
        XCTAssertNil(lyrics?.activeLineIndex(at: 10))
        let synced = Lyrics.parseSyncedOrPlain("[00:01.00]hello")
        XCTAssertEqual(synced?.isSynced, true)
    }

    func testSubsonicDecodesUnifiedCatalogArtistsRandomAndStarred() throws {
        let searchJSON = Data(#"{"subsonic-response":{"status":"ok","searchResult3":{"song":[{"id":"1","title":"One","artist":"A"}],"album":[{"id":"al1","name":"Album","artist":"A"}],"artist":[{"id":"ar1","name":"A","albumCount":2}]}}}"#.utf8)
        let catalog = try SubsonicMusicSource.decodeSearchCatalog(searchJSON, sourceID: "subsonic")
        XCTAssertEqual(catalog.tracks.map(\.title), ["One"])
        XCTAssertEqual(catalog.albums.map(\.title), ["Album"])
        XCTAssertEqual(catalog.artists.map(\.name), ["A"])
        XCTAssertEqual(catalog.artists.first?.albumCount, 2)

        let artistsJSON = Data(#"{"subsonic-response":{"status":"ok","artists":{"index":[{"name":"A","artist":[{"id":"ar1","name":"A","albumCount":2},{"id":"ar2","name":"B"}]}]}}}"#.utf8)
        let artists = try SubsonicMusicSource.decodeArtists(artistsJSON, sourceID: "subsonic")
        XCTAssertEqual(artists.map(\.name), ["A", "B"])

        let artistJSON = Data(#"{"subsonic-response":{"status":"ok","artist":{"id":"ar1","name":"A","album":[{"id":"al1","name":"Album","artist":"A"}]}}}"#.utf8)
        XCTAssertEqual(try SubsonicMusicSource.decodeArtistAlbums(artistJSON, sourceID: "subsonic").map(\.title), ["Album"])

        let randomJSON = Data(#"{"subsonic-response":{"status":"ok","randomSongs":{"song":[{"id":"9","title":"Random"}]}}}"#.utf8)
        XCTAssertEqual(try SubsonicMusicSource.decodeRandomSongs(randomJSON, sourceID: "subsonic").map(\.title), ["Random"])

        let starredJSON = Data(#"{"subsonic-response":{"status":"ok","starred2":{"song":[{"id":"5","title":"Starred"}]}}}"#.utf8)
        XCTAssertEqual(try SubsonicMusicSource.decodeStarredTracks(starredJSON, sourceID: "subsonic").map(\.title), ["Starred"])
    }
}

private struct TestMusicSource: MusicSource {
    let id = "test"
    func search(_ query: String) async throws -> [Track] { [] }
    func streamURL(for track: Track) async throws -> URL {
        URL(string: "https://example.test/audio")!
    }
}

private actor SuspendedMusicSource: MusicSource {
    nonisolated let id = "slow"
    private var continuation: CheckedContinuation<URL, Never>?
    private var started = false
    private var startWaiter: CheckedContinuation<Void, Never>?

    func search(_ query: String) async throws -> [Track] { [] }

    func streamURL(for track: Track) async throws -> URL {
        return await withCheckedContinuation { pending in
            continuation = pending
            started = true
            startWaiter?.resume()
            startWaiter = nil
        }
    }

    func waitUntilRequested() async {
        if started { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func resume() {
        continuation?.resume(returning: URL(string: "https://example.test/audio")!)
        continuation = nil
    }
}

@MainActor
private final class TestAudioEngine: AudioPlaybackEngine {
    private(set) var pauseCount = 0
    private(set) var resumeCount = 0
    private(set) var playCount = 0
    func play(url: URL, headers: [String: String], token: String,
              startAt: Double) async throws { playCount += 1 }
    func pause() -> Bool { pauseCount += 1; return true }
    func resume() -> Bool { resumeCount += 1; return true }
    func stop() {}
}

@MainActor
private final class FailingAudioEngine: AudioPlaybackEngine {
    func play(url: URL, headers: [String: String], token: String,
              startAt: Double) async throws {
        throw AudioPlaybackEngineError.itemFailed("fixture failure")
    }
    func pause() -> Bool { false }
    func resume() -> Bool { false }
    func stop() {}
}
