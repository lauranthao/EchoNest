import XCTest
@testable import EchoNestUI
import MelismaFormats

final class MelismaLyricsTests: XCTestCase {
    /// 行级 LRC 装入前拆字：整排不再一起亮，每字有递增时间。
    func testLineTimedLyricsSweepPerCharacter() throws {
        let lrc = "[00:01.00]你好世界啊\n[00:05.00]第二行歌词\n"
        let document = try LyricsPipeline(.playback).process(lrc).document
        XCTAssertFalse(document.isWordTimed)
        let swept = MelismaLyricsBridge.wordSwept(document)
        XCTAssertTrue(swept.isWordTimed)
        let first = try XCTUnwrap(swept.groups.first?.main)
        XCTAssertEqual(first.words.map(\.text), ["你", "好", "世", "界", "啊"])
        let starts = first.words.map(\.range.start)
        XCTAssertEqual(starts, starts.sorted())
        XCTAssertLessThan(starts[0], starts[4])
        XCTAssertLessThanOrEqual(first.words[4].range.end ?? 0, 5.0)
    }

    /// 带真实逐字时间的增强 LRC 原样保留，不被拆字覆盖。
    func testAuthoredWordTimingPreserved() throws {
        let raw = "[00:01.000]你[00:01.400]好[00:01.800]世界[00:02.600]\n"
            + "[00:05.000]再[00:05.500]见[00:06.000]朋友[00:07.000]\n"
        let document = try LyricsPipeline(.playback).process(raw).document
        XCTAssertTrue(document.isWordTimed)
        let swept = MelismaLyricsBridge.wordSwept(document)
        XCTAssertEqual(swept.groups.first?.main.words.map(\.text),
                       document.groups.first?.main.words.map(\.text))
        XCTAssertEqual(swept.groups.first?.main.words.map(\.range.start),
                       document.groups.first?.main.words.map(\.range.start))
    }

    /// 英文按词扫，空格保留在词尾不丢。
    func testLatinLyricsSweepPerWord() throws {
        let lrc = "[00:01.00]hello brave new world\n[00:06.00]next line here\n"
        let document = try LyricsPipeline(.playback).process(lrc).document
        let swept = MelismaLyricsBridge.wordSwept(document)
        let first = try XCTUnwrap(swept.groups.first?.main)
        XCTAssertEqual(first.text, "hello brave new world")
        XCTAssertGreaterThan(first.words.count, 1)
        XCTAssertTrue(first.hasEffectiveWordTiming)
    }
}
