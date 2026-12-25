import Foundation
import SwiftUI

// Display-layer localization. Internal values (record kind, cleanup
// category, log status keywords) stay in Chinese so persisted data
// and matching logic never change with UI language; L() translates
// only what is shown. Missing keys fall back to English, then to
// the original Chinese string (never blank, never a raw key).
enum PapackLang: String, CaseIterable {
    case auto, en, zhCN = "zh-CN", zhTW = "zh-TW", ja, ko, fr, es, hi, ar, de, it, pt, nl, ru
    var label: String {
        switch self {
        case .auto: return "Auto / 自动"
        case .en: return "English"
        case .zhCN: return "简体中文"
        case .zhTW: return "繁體中文"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .fr: return "Français"
        case .es: return "Español"
        case .hi: return "हिन्दी"
        case .ar: return "العربية"
        case .de: return "Deutsch"
        case .it: return "Italiano"
        case .pt: return "Português"
        case .nl: return "Nederlands"
        case .ru: return "Русский"
        }
    }
    var isRTL: Bool { self == .ar }
    static var stored: PapackLang {
        #if DEBUG
        if let env = ProcessInfo.processInfo.environment["PAPACK_LANG"],
           let lang = PapackLang(rawValue: env) { return lang }
        #endif
        return PapackLang(rawValue: UserDefaults.standard.string(forKey: "papackLanguage") ?? "auto") ?? .auto
    }
    static var effective: PapackLang {
        let s = stored
        if s != .auto { return s }
        for pref in Locale.preferredLanguages.map({ $0.lowercased() }) {
            if pref.hasPrefix("zh-hant") || pref.hasPrefix("zh-tw") || pref.hasPrefix("zh-hk") || pref.hasPrefix("zh-mo") { return .zhTW }
            if pref.hasPrefix("zh") { return .zhCN }
            for lang in PapackLang.allCases where lang != .auto && lang != .zhCN && lang != .zhTW {
                if pref.hasPrefix(lang.rawValue) { return lang }
            }
        }
        return .en
    }
}

private let cacheLock = NSRecursiveLock()
private var l10nCache: [String: [String: String]] = [:]
private var templateCache: [String: [(NSRegularExpression, String)]] = [:]

private func l10nTable(_ code: String) -> [String: String] {
    cacheLock.lock(); defer { cacheLock.unlock() }
    if let t = l10nCache[code] { return t }
    var table: [String: String] = [:]
    if let url = Bundle.main.url(forResource: code, withExtension: "json", subdirectory: "l10n"),
       let data = try? Data(contentsOf: url),
       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
        // Keys were extracted from Swift source, so escapes like
        // \n are literal two characters there but real newlines
        // at runtime; unescape both sides once at load.
        func unesc(_ x: String) -> String {
            x.replacingOccurrences(of: "\\n", with: "\n")
             .replacingOccurrences(of: "\\t", with: "\t")
             .replacingOccurrences(of: "\\\"", with: "\"")
        }
        table = Dictionary(obj.map { (unesc($0.key), unesc($0.value)) }, uniquingKeysWith: { a, _ in a })
    }
    l10nCache[code] = table
    return table
}

private func templates(_ code: String) -> [(NSRegularExpression, String)] {
    cacheLock.lock(); defer { cacheLock.unlock() }
    if let t = templateCache[code] { return t }
    var list: [(NSRegularExpression, String, Int)] = []
    for (k, v) in l10nTable(code) where k.contains("{0}") {
        var pattern = "^"
        var rest = Substring(k)
        while let r = rest.range(of: #"\{\d+\}"#, options: .regularExpression) {
            pattern += NSRegularExpression.escapedPattern(for: String(rest[..<r.lowerBound]))
            pattern += "(.*?)"
            rest = rest[r.upperBound...]
        }
        pattern += NSRegularExpression.escapedPattern(for: String(rest)) + "$"
        if let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) {
            list.append((re, v, k.count))
        }
    }
    list.sort { $0.2 > $1.2 } // most specific (longest key) first
    let pairs = list.map { ($0.0, $0.1) }
    templateCache[code] = pairs
    return pairs
}

private func translate(_ s: String, code: String) -> String? {
    let table = l10nTable(code)
    if let v = table[s] { return v }
    for (re, v) in templates(code) {
        let range = NSRange(s.startIndex..., in: s)
        if let m = re.firstMatch(in: s, range: range) {
            // Single-pass substitution: inserted fragment text
            // (disk names, paths) must never be rescanned for {N}.
            let frags: [String] = (1..<m.numberOfRanges).map { i in
                Range(m.range(at: i), in: s).map { translateFragment(String(s[$0])) } ?? ""
            }
            var out = ""
            var rest = Substring(v)
            while let r = rest.range(of: #"\{(\d+)\}"#, options: .regularExpression) {
                out += rest[..<r.lowerBound]
                let idx = Int(rest[r].dropFirst().dropLast()) ?? -1
                out += (idx >= 0 && idx < frags.count) ? frags[idx] : String(rest[r])
                rest = rest[r.upperBound...]
            }
            out += rest
            return out
        }
    }
    return nil
}

// Captured fragments: exact-table lookup only, never template
// matching again (a pure-placeholder template would recurse).
private func translateFragment(_ s: String) -> String {
    let lang = PapackLang.effective
    if lang == .zhCN || s.isEmpty { return s }
    if let v = l10nTable(lang.rawValue)[s] { return v }
    if lang != .en, let v = l10nTable("en")[s] { return v }
    return s
}

func L(_ s: String) -> String {
    let lang = PapackLang.effective
    if lang == .zhCN { return s }
    if let v = translate(s, code: lang.rawValue) { return v }
    if lang != .en, let v = translate(s, code: "en") { return v }
    return s
}
