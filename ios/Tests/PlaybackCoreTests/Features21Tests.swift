import XCTest
@testable import PlaybackCore

final class Features21Tests: XCTestCase {
    func testM3URoundTrip() {
        let entries = [M3UEntry(title: "晴天", artist: "周杰伦", durationSeconds: 269, path: "a/b.mp3")]
        let parsed = M3UPlaylist.parse(M3UPlaylist.generate(entries: entries))
        XCTAssertEqual(parsed.first?.title, "晴天")
        XCTAssertEqual(parsed.first?.path, "a/b.mp3")
    }
    func testStats() {
        // 一次开播只记 1 次；时长只累加实际推进秒数，不随 tick 涨次数。
        let store = PlayStatsStore()
        let track = Track(id: "1", title: "歌", artist: "歌手", album: "专辑")
        let session = store.beginSession(track: track)
        for _ in 0..<240 { store.addListened(sessionID: session, seconds: 0.25) }
        store.endSession(sessionID: session)
        XCTAssertEqual(store.totalPlayCount, 1)
        XCTAssertEqual(store.totalListenedSeconds, 60, accuracy: 0.001)
        XCTAssertEqual(store.topArtists().first?.artist, "歌手")
        let summary = store.summary(period: .all)
        XCTAssertEqual(summary.distinctTracks, 1)
        XCTAssertEqual(summary.topAlbums.first?.album, "专辑")
        XCTAssertEqual(summary.activeDays, 1)
    }
    func testStatsPeriods() {
        let store = PlayStatsStore()
        let track = Track(id: "1", title: "歌", artist: "歌手")
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15))!
        store.record(track: track, listenedSeconds: 100, at: now)
        store.record(track: track, listenedSeconds: 50,
                     at: calendar.date(byAdding: .month, value: -1, to: now)!)
        store.record(track: track, listenedSeconds: 25,
                     at: calendar.date(byAdding: .year, value: -1, to: now)!)
        XCTAssertEqual(store.summary(period: .month, now: now, calendar: calendar).playCount, 1)
        XCTAssertEqual(store.summary(period: .year, now: now, calendar: calendar).playCount, 2)
        XCTAssertEqual(store.summary(period: .all, now: now, calendar: calendar).playCount, 3)
        XCTAssertEqual(store.summary(period: .all, now: now, calendar: calendar).listenedSeconds, 175)
    }
    func testStatsLegacyDiscarded() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("echonest-stats-legacy-test.json")
        try Data(#"{"trackStats":{},"dailyStats":{}}"#.utf8).write(to: url)
        let store = PlayStatsStore(fileURL: url)
        XCTAssertTrue(store.legacyStatsDiscarded)
        XCTAssertEqual(store.totalPlayCount, 0)
    }
    func testFormat() {
        XCTAssertTrue(AudioFormatInfo(fileExtension: "flac").isLossless)
        XCTAssertFalse(AudioFormatInfo(fileExtension: "mp3").isLossless)
    }
    func testEQPreset() {
        XCTAssertEqual(EQSettings.pop.gains.count, 10)
    }
    func testStrictMatch() {
        let candidate = MetadataCandidate(
            source: .iTunes, externalID: "1", title: "晴天",
            artist: "周杰伦", durationSeconds: 270)
        XCTAssertTrue(OnlineMetadataService.isStrictMatch(
            candidate, title: "晴天", artist: "周杰伦", duration: 269))
        XCTAssertFalse(OnlineMetadataService.isStrictMatch(
            candidate, title: "晴天", artist: "别人", duration: 269))
    }
    func testAutoMatchTiers() {
        // 繁简 + 无时长也判过
        let trad = MetadataCandidate(
            source: .deezer, externalID: "2", title: "晴天",
            artist: "周杰倫", durationSeconds: 270)
        XCTAssertEqual(OnlineMetadataService.autoMatchTier(
            trad, title: "晴天", artist: "周杰伦", duration: nil), 0)
        // 括号注记 + 主歌手
        let bracket = MetadataCandidate(
            source: .iTunes, externalID: "3", title: "晴天",
            artist: "周杰伦", durationSeconds: 272)
        XCTAssertEqual(OnlineMetadataService.autoMatchTier(
            bracket, title: "晴天 (Official Audio)", artist: "周杰伦",
            duration: 270), 2)
        // 版本词不一致不套（原版 vs 伴奏）
        let karaoke = MetadataCandidate(
            source: .iTunes, externalID: "4", title: "晴天 (伴奏)",
            artist: "周杰伦", durationSeconds: 270)
        XCTAssertNil(OnlineMetadataService.autoMatchTier(
            karaoke, title: "晴天", artist: "周杰伦", duration: 270))
        // 时长差太大不套
        XCTAssertNil(OnlineMetadataService.autoMatchTier(
            bracket, title: "晴天", artist: "周杰伦", duration: 200))
        // 搜索词清洗
        XCTAssertEqual(OnlineMetadataService.cleanedSearchTitle(
            "01. 晴天【320K】.mp3"), "晴天")
    }
    func testCoverCandidateStrict() {
        func cand(_ id: String, album: String, duration: Double,
                  title: String = "晴天") -> MetadataCandidate {
            MetadataCandidate(
                source: .netease, externalID: id, title: title,
                artist: "周杰伦", album: album, durationSeconds: duration,
                artworkURL: URL(string: "https://example.com/\(id).jpg"))
        }
        let right = cand("1", album: "叶惠美", duration: 269)
        let wrongAlbum = cand("2", album: "精选集", duration: 269)
        // 专辑对上才套，专辑不一致不套
        XCTAssertEqual(OnlineMetadataService.coverCandidate(
            title: "晴天", artist: "周杰伦", duration: 269,
            album: "叶惠美", from: [wrongAlbum, right])?.id, right.id)
        XCTAssertNil(OnlineMetadataService.coverCandidate(
            title: "晴天", artist: "周杰伦", duration: 269,
            album: "叶惠美", from: [wrongAlbum]))
        // 没专辑信息、两个不同专辑时长都对上：歧义不套
        XCTAssertNil(OnlineMetadataService.coverCandidate(
            title: "晴天", artist: "周杰伦", duration: 269,
            album: nil, from: [right, wrongAlbum]))
        // 版本区分信息不一致不套
        let part2 = cand("3", album: "叶惠美", duration: 269,
                         title: "晴天 (Part 2)")
        XCTAssertNil(OnlineMetadataService.coverCandidate(
            title: "晴天", artist: "周杰伦", duration: 269,
            album: "叶惠美", from: [part2]))
        // 时长差太大不套
        XCTAssertNil(OnlineMetadataService.coverCandidate(
            title: "晴天", artist: "周杰伦", duration: 200,
            album: "叶惠美", from: [right]))
    }
}
