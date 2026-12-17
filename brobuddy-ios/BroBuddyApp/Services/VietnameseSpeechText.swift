import Foundation

/// Rewrites Vietnamese replies into words a TTS voice reads correctly: years, numbers,
/// dates, times, percentages, money and units. Swift twin of the Mac server's
/// brobuddy_core/voice/vi_text.py; both are checked against vi_speech_cases.json.
enum VietnameseSpeechText {
    private static let digits = ["không", "một", "hai", "ba", "bốn", "năm", "sáu", "bảy", "tám", "chín"]
    private static let scales = ["", "nghìn", "triệu", "tỷ", "nghìn tỷ", "triệu tỷ"]
    private static let letter = "A-Za-zÀ-ỹĐđ"
    private static let units: [(String, String)] = [
        ("km/h", "ki lô mét trên giờ"), ("°C", "độ xê"), ("°F", "độ ép"), ("m²", "mét vuông"),
        ("km", "ki lô mét"), ("kg", "ki lô gam"), ("cm", "xăng ti mét"), ("mm", "mi li mét"),
        ("ml", "mi li lít"), ("mg", "mi li gam"), ("GB", "gi ga bai"), ("MB", "mê ga bai"),
        ("VNĐ", "đồng"), ("VND", "đồng"), ("USD", "đô la"), ("tr", "triệu"),
        ("%", "phần trăm"), ("°", "độ"), ("đ", "đồng"), ("₫", "đồng"), ("k", "nghìn"),
        ("m", "mét"), ("g", "gam"),
    ]
    private static let numberPattern = #"\d+(?:[.,]\d+)*"#

    /// Markup-free speech text; only Vietnamese is rewritten.
    static func forSpeech(_ text: String, language: String) -> String {
        let clean = SpeechMarkup.strip(text)
        return language == "vi" ? normalize(clean) : clean
    }

    // MARK: - Numbers

    private static func triple(_ n: Int, full: Bool) -> [String] {
        let hundreds = n / 100, tens = n / 10 % 10, unit = n % 10
        var words: [String] = []
        if hundreds > 0 || full { words += [digits[hundreds], "trăm"] }
        if tens == 0 {
            if unit > 0 {
                if hundreds > 0 || full { words.append("linh") }
                words.append(digits[unit])
            }
        } else if tens == 1 {
            words.append("mười")
            if unit == 5 { words.append("lăm") } else if unit > 0 { words.append(digits[unit]) }
        } else {
            words += [digits[tens], "mươi"]
            switch unit {
            case 0: break
            case 1: words.append("mốt")
            case 4: words.append("tư")
            case 5: words.append("lăm")
            default: words.append(digits[unit])
            }
        }
        return words
    }

    static func numberWords(_ value: Int) -> String {
        if value == 0 { return "không" }
        if value < 0 { return "âm " + numberWords(-value) }
        var groups: [Int] = []
        var n = value
        while n > 0 { groups.append(n % 1000); n /= 1000 }
        if groups.count > scales.count { return digitWords(String(value)) }
        var words: [String] = []
        for index in stride(from: groups.count - 1, through: 0, by: -1) where groups[index] != 0 {
            words += triple(groups[index], full: !words.isEmpty)
            if !scales[index].isEmpty { words.append(scales[index]) }
        }
        return words.joined(separator: " ")
    }

    static func digitWords(_ text: String) -> String {
        text.compactMap { $0.wholeNumberValue }.map { digits[$0] }.joined(separator: " ")
    }

    /// Whole-number words for a digit string; digit by digit beyond the largest scale (Python parity).
    private static func wholeWords(_ text: String) -> String {
        let clean = text.filter(\.isNumber)
        guard clean.count <= 18, let value = Int(clean) else { return digitWords(clean) }
        return numberWords(value)
    }

    private static func fractionWords(_ text: String) -> String {
        if text.hasPrefix("0") || text.count > 3 { return digitWords(text) }
        return wholeWords(text)
    }

    static func readNumber(_ token: String) -> String {
        if token.contains("."), token.contains(",") {
            let decimal: Character = token.lastIndex(of: ".")! > token.lastIndex(of: ",")! ? "." : ","
            let cut = token.lastIndex(of: decimal)!
            return wholeWords(String(token[..<cut])) + " phẩy " + fractionWords(String(token[token.index(after: cut)...]))
        }
        for sep: Character in [".", ","] where token.contains(sep) {
            let parts = token.split(separator: sep, omittingEmptySubsequences: false).map(String.init)
            let grouped = (1...3).contains(parts[0].count) && parts.dropFirst().allSatisfy { $0.count == 3 }
            if grouped && (parts.count > 2 || parts[0] != "0") { return wholeWords(parts.joined()) }
            if parts.count == 2 { return wholeWords(parts[0]) + " phẩy " + fractionWords(parts[1]) }
            return parts.map(wholeWords).joined(separator: " chấm ")
        }
        return wholeWords(token)
    }

    private static func month(_ n: Int) -> String { n == 4 ? "tư" : numberWords(n) }
    private static func ordinal(_ n: Int) -> String { n == 1 ? "nhất" : n == 4 ? "tư" : numberWords(n) }

    private static func date(day: String, month m: String, year: String?, precededByDay: Bool) -> String? {
        guard let d = Int(day), let mo = Int(m), (1...31).contains(d), (1...12).contains(mo) else { return nil }
        var words = (precededByDay ? "" : "ngày ") + "\(numberWords(d)) tháng \(month(mo))"
        if let year, let y = Int(year) { words += " năm " + numberWords(y) }
        return words
    }

    // MARK: - Rewriting

    /// Replaces each match with `transform(groups)`; nil keeps the original text.
    private static func replace(_ text: String, _ pattern: String, caseInsensitive: Bool = false,
                                _ transform: ([String?]) -> String?) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else {
            return text
        }
        var result = text
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let groups: [String?] = (0..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) }
            }
            guard let whole = Range(match.range, in: text), let replacement = transform(groups) else { continue }
            let start = result.index(result.startIndex, offsetBy: text.distance(from: text.startIndex, to: whole.lowerBound))
            let end = result.index(start, offsetBy: text.distance(from: whole.lowerBound, to: whole.upperBound))
            result.replaceSubrange(start..<end, with: replacement)
        }
        return result
    }

    static func normalize(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var s = replace(text, #"https?://\S+|www\.\S+"#) { _ in "đường dẫn" }
        s = s.replacingOccurrences(of: "v.v.", with: "vân vân").replacingOccurrences(of: "&", with: " và ")
        s = replace(s, #"\bTP\.?\s?HCM\b"#) { _ in "Thành phố Hồ Chí Minh" }
        s = replace(s, #"\bTP\.\s?"#) { _ in "thành phố " }
        // The assistant's name, as a Vietnamese speaker says it (BroBuddy; the old name Jarvis still reads as before).
        s = replace(s, #"\bJ\.A\.R\.V\.I\.S\.(?=\s+[a-zà-ỹđ])"#) { _ in "Gia vít" }
        s = replace(s, #"\bJ\.?A\.?R\.?V\.?I\.?S\b(?!\.[A-Za-z])"#, caseInsensitive: true) { _ in "Gia vít" }
        s = replace(s, #"\bBro[\s-]?Buddy\b(?!\.[A-Za-z])"#, caseInsensitive: true) { _ in "Brô Bá-đi" }

        // Phone numbers are read digit by digit.
        s = replace(s, #"(?<![\d.,])(?:\+84|0)\d{9,10}(?![\d.,])"#) { " " + digitWords($0[0]!) + " " }

        s = replace(s, #"(ngày\s+|mùng\s+)?\b(\d{1,2})[/-](\d{1,2})[/-](\d{2}|\d{4})\b"#, caseInsensitive: true) { g in
            date(day: g[2]!, month: g[3]!, year: g[4], precededByDay: g[1] != nil).map { (g[1] ?? "") + $0 }
        }
        s = replace(s, #"(ngày\s+|mùng\s+)?\b(\d{1,2})/(\d{1,2})\b(?!/\d)"#, caseInsensitive: true) { g in
            date(day: g[2]!, month: g[3]!, year: nil, precededByDay: g[1] != nil).map { (g[1] ?? "") + $0 }
        }

        let clock: ([String?]) -> String? = { g in
            guard let hour = Int(g[1]!), hour <= 24 else { return nil }
            let minute = g[2].flatMap { Int($0) } ?? 0
            guard minute <= 59 else { return nil }
            return " \(numberWords(hour)) giờ" + (minute > 0 ? " \(numberWords(minute)) phút" : "") + " "
        }
        s = replace(s, #"\b(\d{1,2}):(\d{2})(?::\d{2})?\b"#, clock)
        s = replace(s, #"\b(\d{1,2})h(\d{2})?(?![\#(letter)\d])"#, clock)

        s = replace(s, #"\b(tháng)\s+(\d{1,2})\b"#, caseInsensitive: true) { g in
            guard let n = Int(g[2]!), (1...12).contains(n) else { return nil }
            return "\(g[1]!) \(month(n))"
        }
        s = replace(s, #"\b(thứ)\s+(\d{1,2})\b"#, caseInsensitive: true) { g in "\(g[1]!) \(ordinal(Int(g[2]!)!))" }

        // Currency written before the amount.
        s = replace(s, #"\$\s?(\#(numberPattern))"#) { "\($0[1]!) USD" }
        s = replace(s, #"€\s?(\#(numberPattern))"#) { "\($0[1]!) ơ rô" }

        // Ranges and negative numbers.
        s = replace(s, #"(?<=\d)\s*[–—-]\s*(?=\d)"#) { _ in " đến " }
        s = replace(s, #"(?<![\#(letter)\d])-(?=\d)"#) { _ in " âm " }

        let unitPattern = units.map { NSRegularExpression.escapedPattern(for: $0.0) }.joined(separator: "|")
        let unitWords = Dictionary(units, uniquingKeysWith: { first, _ in first })
        s = replace(s, #"(?<![\w.,])(\#(numberPattern))(?:\s?(\#(unitPattern))(?![\#(letter)\d]))?"#) { g in
            let words = readNumber(g[1]!)
            if let unit = g[2], let spoken = unitWords[unit] { return " \(words) \(spoken) " }
            return " \(words) "
        }

        s = s.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #" +([,.!?;:…)])"#, with: "$1", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
