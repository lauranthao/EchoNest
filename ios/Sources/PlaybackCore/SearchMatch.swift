import Foundation

/// 搜索/筛选用的查询匹配：和在线元数据匹配同一套归一化（简繁互转、折叠大小写/重音/全半角、
/// `&` 当 and、feat./ft 归一、标点当空格），再按词匹配。
///
/// 规则：
/// - 查询整体去掉空格后是文本子串 → 命中（原行为：`lovestory` 命中 `Love Story`）；
/// - 否则查询按空格切出的每个词都出现在文本里 → 命中，不要求先后或相邻
///   （`taylor love` 命中 `Taylor Swift - Love Story`）。
/// 空查询（只有标点/空白）不命中任何文本，也视为“没有筛选词”。
public struct EchoSearchQuery: Equatable, Sendable {
    public let raw: String
    /// 归一化并去重后的查询词（保留空格的归一化结果按空格切分）。
    public let tokens: [String]
    /// 查询去掉空格后的连写形式（`love story` → `lovestory`）。
    public let compact: String

    public init(_ query: String) {
        raw = query
        let normalized = EchoSearchNormalization.normalized(query)
        var seen = Set<String>()
        var list: [String] = []
        for part in normalized.split(separator: " ") {
            let token = String(part)
            if seen.insert(token).inserted { list.append(token) }
        }
        tokens = list
        compact = list.joined()
    }

    /// 没有可用的搜索词（空白、纯标点都算空）。
    public var isEmpty: Bool { tokens.isEmpty }

    /// 按归一化后的词比较：多余空白、大小写、全半角不同但搜出来一样的查询视为同一查询。
    public static func == (lhs: EchoSearchQuery, rhs: EchoSearchQuery) -> Bool {
        lhs.tokens == rhs.tokens
    }

    /// 单个字段是否命中。
    public func matches(_ text: String) -> Bool {
        matchesAllFields([text])
    }

    /// 多个字段（歌名/歌手/专辑）联合是否命中：查询词可以分散在不同字段里。
    public func matchesAllFields(_ texts: [String]) -> Bool {
        guard !isEmpty else { return false }
        let hay = EchoSearchNormalization.normalized(texts.joined(separator: " "))
        guard !hay.isEmpty else { return false }
        let compactHay = hay.split(separator: " ").joined()
        if !compact.isEmpty, compactHay.contains(compact) { return true }
        return tokens.allSatisfy { hay.contains($0) }
    }
}

/// 查询归一化的小缓存：一次搜索要给成百上千首歌的字段做简繁/折叠，
/// 同一个字段文本反复用同一次结果。线程安全，超出上限整表清空。
enum EchoSearchNormalization {
    private static let lock = NSLock()
    private static var cache: [String: String] = [:]

    static func normalized(_ text: String) -> String {
        if text.isEmpty { return "" }
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[text] { return hit }
        let value = OnlineMetadataService.normalizedForMatching(text)
        if cache.count > 30000 { cache.removeAll(keepingCapacity: true) }
        cache[text] = value
        return value
    }
}
