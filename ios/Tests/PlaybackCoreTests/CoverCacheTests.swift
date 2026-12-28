import XCTest
@testable import PlaybackCore

final class CoverCacheTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cover-cache-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testStoreThenDiskHitAcrossInstances() async {
        let cache = CoverCache(directory: directory)
        let data = Data(repeating: 0xAB, count: 2048)
        cache.store(data, forKey: "v1|track|subsonic@host|art1|300")
        // 写盘是异步队列，等它落盘。
        var usage: Int64 = 0
        for _ in 0..<50 where usage == 0 {
            usage = await cache.diskUsageBytes()
            if usage == 0 { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
        XCTAssertEqual(usage, 2048)
        // 新实例（模拟重启）内存为空，应命中磁盘。
        let reopened = CoverCache(directory: directory)
        let loaded = await reopened.data(forKey: "v1|track|subsonic@host|art1|300")
        XCTAssertEqual(loaded, data)
        let miss = await reopened.data(forKey: "v1|track|subsonic@host|nope|300")
        XCTAssertNil(miss)
    }

    func testNegativeCacheExpires() async {
        let cache = CoverCache(directory: directory, negativeTTL: 0.05)
        cache.storeNegative(forKey: "k")
        let negativeK = await cache.isNegativeCached(forKey: "k")
        XCTAssertTrue(negativeK)
        try? await Task.sleep(nanoseconds: 80_000_000)
        let expiredK = await cache.isNegativeCached(forKey: "k")
        XCTAssertFalse(expiredK)
        // 成功写入清掉负缓存。
        cache.storeNegative(forKey: "k2")
        cache.store(Data([1, 2, 3]), forKey: "k2")
        let clearedK2 = await cache.isNegativeCached(forKey: "k2")
        XCTAssertFalse(clearedK2)
    }

    func testLRUTrimOverLimit() async {
        let cache = CoverCache(directory: directory, maxDiskBytes: 3000)
        for index in 0..<5 {
            cache.store(Data(repeating: UInt8(index), count: 1000), forKey: "k\(index)")
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        var usage = await cache.diskUsageBytes()
        for _ in 0..<50 where usage > 3000 {
            try? await Task.sleep(nanoseconds: 20_000_000)
            usage = await cache.diskUsageBytes()
        }
        XCTAssertLessThanOrEqual(usage, 3000)
        // 最近写入的还在。
        let reopened = CoverCache(directory: directory, maxDiskBytes: 3000)
        let newest = await reopened.data(forKey: "k4")
        XCTAssertNotNil(newest)
    }

    func testClear() async {
        let cache = CoverCache(directory: directory)
        cache.store(Data(repeating: 1, count: 500), forKey: "a")
        cache.storeNegative(forKey: "b")
        _ = await cache.diskUsageBytes()
        await cache.clear()
        let usage = await cache.diskUsageBytes()
        XCTAssertEqual(usage, 0)
        let loaded = await cache.data(forKey: "a")
        XCTAssertNil(loaded)
        let clearedB = await cache.isNegativeCached(forKey: "b")
        XCTAssertFalse(clearedB)
    }
}
