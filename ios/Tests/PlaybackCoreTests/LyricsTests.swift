import XCTest
@testable import PlaybackCore

final class LyricsTests: XCTestCase {
    func testEmptyAndMetadataOnly() {
        XCTAssertTrue(LyricsParser.parse("").isEmpty)
        let metadataOnly = LyricsParser.parse("[ti:Song]\n[ar:Artist]\nno timestamps here")
        XCTAssertTrue(metadataOnly.isEmpty)
        XCTAssertEqual(metadataOnly.title, "Song")
        XCTAssertEqual(metadataOnly.artist, "Artist")
    }

    func testMultipleTimestampsPerLine() {
        let lyrics = LyricsParser.parse("[00:10.00][01:20.50]chorus")
        XCTAssertEqual(lyrics.lines.count, 2)
        XCTAssertEqual(lyrics.lines[0].time, 10, accuracy: 0.001)
        XCTAssertEqual(lyrics.lines[1].time, 80.5, accuracy: 0.001)
        XCTAssertEqual(lyrics.lines.map(\.text), ["chorus", "chorus"])
    }

    func testOutOfOrderLinesAreSorted() {
        let lyrics = LyricsParser.parse("[00:30.00]third\n[00:10.00]first\n[00:20]second")
        XCTAssertEqual(lyrics.lines.map(\.text), ["first", "second", "third"])
        XCTAssertEqual(lyrics.lines.map(\.time), [10, 20, 30])
    }

    func testOffsetShiftsLinesEarlier() {
        let lyrics = LyricsParser.parse("[offset:500]\n[00:10.00]line\n[00:00.20]early")
        XCTAssertEqual(lyrics.offsetMilliseconds, 500)
        // 0.2 - 0.5 clamps to 0 instead of going negative.
        XCTAssertEqual(lyrics.lines.map(\.time), [0, 9.5])
    }

    func testNegativeOffsetShiftsLinesLater() {
        let lyrics = LyricsParser.parse("[offset:-250]\n[00:10.00]line")
        XCTAssertEqual(lyrics.lines.first?.time ?? -1, 10.25, accuracy: 0.001)
    }

    func testTimestampFormats() {
        let lyrics = LyricsParser.parse(
            "[00:05]a\n[00:06.5]b\n[00:07.250]c\n[01:02:03.00]d"
        )
        XCTAssertEqual(lyrics.lines.map(\.time), [5, 6.5, 7.25, 3723])
    }

    func testInvalidTimestampsIgnoredAndEmptyLinesKept() {
        let lyrics = LyricsParser.parse("[99:99.99]bad\n[00:10.00]\n[00:20.00]real")
        XCTAssertEqual(lyrics.lines.map(\.text), ["", "real"])
    }

    func testActiveLineLookup() {
        let lyrics = LyricsParser.parse("[00:10.00]a\n[00:20.00]b\n[00:30.00]c")
        XCTAssertNil(lyrics.activeLineIndex(at: 9.99))
        XCTAssertEqual(lyrics.activeLineIndex(at: 10), 0)
        XCTAssertEqual(lyrics.activeLineIndex(at: 25), 1)
        XCTAssertEqual(lyrics.activeLine(at: 999)?.text, "c")
    }

    func testSidecarURLAndLoading() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let audioURL = directory.appendingPathComponent("song.flac")
        XCTAssertEqual(
            LyricsLoader.sidecarURL(forAudioURL: audioURL).lastPathComponent,
            "song.lrc"
        )
        XCTAssertNil(LyricsLoader.loadSidecar(forAudioURL: audioURL))

        try "[00:01.00]hello".write(
            to: LyricsLoader.sidecarURL(forAudioURL: audioURL),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertEqual(LyricsLoader.loadSidecar(forAudioURL: audioURL)?.lines.first?.text, "hello")
    }

    func testRawTextRetainedForWordTimedFormats() {
        let yrc = "[1000,2000](1000,500,0)你(1500,500,0)好"
        let parsed = Lyrics.parseSyncedOrPlain(yrc)
        XCTAssertEqual(parsed?.rawText, yrc)
        let lrc = "[00:01.00]hello"
        XCTAssertEqual(Lyrics.parseSyncedOrPlain(lrc)?.rawText, lrc)
        XCTAssertEqual(Lyrics.plainText("hello")?.rawText, "hello")
    }

    func testWordTimedSidecarExtensions() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("song.flac")
        let yrc = "[1000,2000](1000,500,0)你(1500,500,0)好"
        try yrc.write(
            to: directory.appendingPathComponent("song.yrc"),
            atomically: true, encoding: .utf8)
        XCTAssertEqual(LyricsLoader.loadSidecar(forAudioURL: audioURL)?.rawText, yrc)
    }
}
