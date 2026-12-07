import Foundation

/// Title normalization and query relevance, ported from LibreTV's `cms-parser.ts`.
public enum TitleMatching {
    /// Lowercases and drops whitespace, punctuation and symbols, so 「摔跤吧!爸爸」 matches 「摔跤吧！爸爸」.
    public static func normalize(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in s.lowercased().unicodeScalars {
            switch scalar.properties.generalCategory {
            case .spaceSeparator, .lineSeparator, .paragraphSeparator, .control,
                 .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
                 .initialPunctuation, .finalPunctuation, .otherPunctuation,
                 .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
                continue
            default:
                if scalar.properties.isWhitespace { continue }
                out.append(scalar)
            }
        }
        return String(out)
    }

    public static func isRelevant(_ name: String, query: String) -> Bool {
        guard let prepared = PreparedQuery(query) else { return true }
        return prepared.matches(name)
    }

    /// Drops results that do not match the query; some sources do fuzzy OR searches.
    public static func filterRelevant(_ hits: [SearchHit], query: String) -> [SearchHit] {
        guard let prepared = PreparedQuery(query) else { return hits }
        return hits.filter { prepared.matches($0.name) }
    }

    /// The series name without a season suffix: 「庆余年第二季」 → 「庆余年」.
    public static func seriesBase(_ title: String) -> String {
        if let season = seasonInfo(title) { return season.base.trimmingCharacters(in: .whitespaces) }
        return sequelInfo(title)?.base ?? title
    }

    /// Film sequels written without a space: 「流浪地球2」 → (「流浪地球」, 2). Needs at least two non-digit characters before the number.
    public static func sequelInfo(_ title: String) -> (base: String, number: Int)? {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        let digits = String(trimmed.reversed().prefix { $0.isASCIIDigit }.reversed())
        let base = String(trimmed.dropLast(digits.count))
        guard (1...2).contains(digits.count), let number = Int(digits), number > 0,
              normalize(base).filter({ !$0.isASCIIDigit }).count >= 2 else { return nil }
        return (base, number)
    }

    /// Season parsed from a title's 「第N季」 or standalone trailing number, allowing trailing notes like 「粤语」.
    public static func seasonInfo(_ title: String) -> (base: String, number: Int)? {
        parseSeasonSuffix(title, allowAnnotations: true, bareNeedsSpace: true).map { ($0.base, $0.number) }
    }

    struct Season {
        var base: String
        var number: Int
        var explicit: Bool
    }

    struct PreparedQuery {
        var normalized: String
        var season: Season?
        var tokens: [String]

        init?(_ query: String) {
            normalized = TitleMatching.normalize(query)
            if normalized.isEmpty { return nil }
            season = TitleMatching.parseSeasonSuffix(query, allowAnnotations: false, bareNeedsSpace: false)
            tokens = query.split(whereSeparator: { $0.isWhitespace }).map { TitleMatching.normalize(String($0)) }.filter { !$0.isEmpty }
        }

        func matchesNormalized(_ normalizedName: String) -> Bool {
            if TitleMatching.includesKeyword(normalizedName, normalized) { return true }
            return tokens.count > 1 && tokens.allSatisfy { TitleMatching.includesKeyword(normalizedName, $0) }
        }

        func matches(_ name: String) -> Bool {
            let normalizedName = TitleMatching.normalize(name)
            if normalizedName.isEmpty { return false }
            if let season, let titleSeason = TitleMatching.parseSeasonSuffix(name, allowAnnotations: true, bareNeedsSpace: true) {
                if season.number != titleSeason.number { return false }
                if season.explicit || titleSeason.explicit, let baseQuery = PreparedQuery(season.base) {
                    return baseQuery.matchesNormalized(TitleMatching.normalize(titleSeason.base))
                }
            }
            return matchesNormalized(normalizedName)
        }
    }

    // Only a standalone trailing number or an explicit 「第N季」 counts as a season, so 「电影2」 is not season 2.
    static func parseSeasonSuffix(_ title: String, allowAnnotations: Bool, bareNeedsSpace: Bool) -> Season? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitPattern = allowAnnotations
            ? #"^(.*?)\s*第\s*([1-9]\d?|[一二两三四五六七八九十]{1,3})\s*季.*$"#
            : #"^(.*?)\s*第\s*([1-9]\d?|[一二两三四五六七八九十]{1,3})\s*季$"#
        let barePattern = bareNeedsSpace ? #"^(.*?)\s+([1-9]\d?)$"# : #"^(.*?)\s*([1-9]\d?)$"#
        let explicit = captures(explicitPattern, in: trimmed)
        guard let match = explicit ?? captures(barePattern, in: trimmed), match.count == 2 else { return nil }
        guard !normalize(match[0]).isEmpty else { return nil }
        guard let number = Int(match[1]) ?? chineseNumber(match[1]) else { return nil }
        return Season(base: match[0], number: number, explicit: explicit != nil)
    }

    static func chineseNumber(_ raw: String) -> Int? {
        let digits = Array("零一二三四五六七八九")
        let value = raw.replacingOccurrences(of: "两", with: "二")
        func digit(_ c: Character) -> Int? { digits.firstIndex(of: c) }
        if value.count == 1, let c = value.first, let d = digit(c), d > 0 { return d }
        let parts = value.split(separator: "十", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count <= 1, parts[1].count <= 1 else { return nil }
        let tens = parts[0].first.map { digit($0) } ?? 1
        let units = parts[1].first.map { digit($0) } ?? 0
        guard let tens, let units else { return nil }
        return tens * 10 + units
    }

    /// Numbers must match whole: season 2 must not match 12 or 20.
    static func includesKeyword(_ title: String, _ keyword: String) -> Bool {
        let t = Array(title)
        let k = Array(keyword)
        guard !t.isEmpty, !k.isEmpty, k.count <= t.count else { return false }
        let keywordStartsWithDigit = k.first?.isASCIIDigit == true
        let keywordEndsWithDigit = k.last?.isASCIIDigit == true
        for start in 0...(t.count - k.count) where Array(t[start..<(start + k.count)]) == k {
            let before = start > 0 ? t[start - 1] : nil
            let afterIndex = start + k.count
            let after = afterIndex < t.count ? t[afterIndex] : nil
            let beforeOK = !keywordStartsWithDigit || before?.isASCIIDigit != true
            let afterOK = !keywordEndsWithDigit || after?.isASCIIDigit != true
            if beforeOK && afterOK { return true }
        }
        return false
    }

    static func captures(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            guard let range = Range(match.range(at: index), in: text) else { return "" }
            return String(text[range])
        }
    }
}

extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
