#if os(macOS)
import Foundation

/// Swift twin of brobuddy_core/security/sensitive.py: what counts as a private field or text
/// (English + Vietnamese). Both sides are checked against brobuddy-core/tests/fixtures/
/// sensitive_fields.json; change a rule only together with a fixture case.
/// Used wherever the Mac app itself points at or highlights something on screen.
enum SensitiveFields {
    static let secureRoles: Set<String> = ["AXSecureTextField"]
    static let inputRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField", "AXSearchField"]

    private static func compile(_ parts: [String]) -> NSRegularExpression {
        // Whole word: not touching a letter or digit (underscore counts as a separator).
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"(?<![^\W_])(?:"# + parts.joined(separator: "|") + #")(?![^\W_])"#)
    }

    private static let folded = compile([
        // credentials
        #"pass ?words?"#, #"passwd"#, #"pwd"#, #"pass ?codes?"#, #"pass ?phrases?"#, #"credentials?"#, #"secrets?"#,
        #"pin(?! (?:to|tab|tabs|this|it|the|message|chat|post|note|item|on|in|as|up|down)(?![^\W_]))"#,
        #"secure text(?: field)?"#,
        // payment cards
        #"cv[cv]2?"#, #"csc"#, #"card verification(?: value| code)?"#, #"card security code"#,
        #"(?:credit|debit|bank|atm|payment) cards?"#, #"card (?:number|no|num|details|#)"#, #"cc (?:number|csc|exp|cvc|num)"#,
        #"(?:expiry|expiration|expire)(?: date)?"#, #"exp date"#, #"security code"#,
        // identity
        #"ssn"#, #"social security(?: number)?"#, #"tax id"#, #"tax identification(?: number)?"#, #"taxpayer(?: id)?"#,
        #"passport(?: number| no| id)?"#, #"drivers? licen[cs]e(?: number)?"#, #"driving licen[cs]e(?: number)?"#,
        // one-time codes
        #"otp"#, #"one time (?:pass ?words?|codes?|pins?)"#, #"2fa"#, #"two ?(?:factor|step)(?: code)?"#,
        #"verification codes?"#, #"auth(?:entication)? codes?"#, #"authenticator(?: code)?"#, #"security answer"#,
        // bank
        #"routing number"#, #"account number"#, #"acct number"#, #"iban"#, #"swift(?: code| number| ?/ ?bic)"#, #"bic ?/ ?swift"#,
        #"bic code"#, #"sort code"#,
        // keys and secrets
        #"seed phrase"#, #"recovery phrase"#, #"secret recovery(?: phrase)?"#, #"mnemonic(?: phrase)?"#, #"recovery (?:key|code)s?"#,
        #"backup phrase"#, #"private keys?"#, #"secret keys?"#, #"api ?keys?"#, #"api ?tokens?"#, #"access tokens?"#,
        #"auth tokens?"#, #"tokens?"#, #"bearer(?: token)?"#, #"client secret"#,
        // Vietnamese (without tone marks; unambiguous once folded)
        #"mat khau"#, #"ma pin"#, #"ma otp"#, #"ma xac thuc"#, #"ma xac minh"#, #"ma bao mat"#, #"ma the"#, #"ma 2fa"#,
        #"so the tin dung"#, #"so the ngan hang"#, #"so the atm"#, #"so tai khoan"#, #"cccd"#, #"cmnd"#, #"can cuoc cong dan"#,
        #"chung minh nhan dan"#, #"ho chieu"#, #"ma so thue"#, #"bang lai xe"#, #"giay phep lai xe"#, #"cum tu khoi phuc"#,
        #"ma khoi phuc"#, #"khoa rieng"#, #"khoa api"#, #"xac thuc hai yeu to"#,
    ])
    /// "số thẻ" folds to "so the" ("so the user…"), so these need their tone marks.
    private static let accented = compile([#"số thẻ"#, #"mật khẩu"#, #"mã pin"#, #"mã otp"#])

    /// NFC, camelCase split, `_`/dashes as spaces, apostrophes dropped, lowercased.
    static func prepare(_ text: String) -> String {
        var s = text.precomposedStringWithCanonicalMapping
        for (pattern, with) in [(#"(?<=[a-z])(?=[A-Z])"#, " "), (#"[_\-\u2010-\u2015]+"#, " "), (#"['\u2019`]"#, ""), (#"\s+"#, " ")] {
            s = s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// prepare() without diacritics (đ -> d).
    static func fold(_ text: String) -> String {
        let scalars = prepare(text).replacingOccurrences(of: "đ", with: "d").decomposedStringWithCanonicalMapping
            .unicodeScalars.filter { $0.properties.generalCategory != .nonspacingMark }
        return String(String.UnicodeScalarView(scalars)).precomposedStringWithCanonicalMapping
    }

    private static func matches(_ regex: NSRegularExpression, _ s: String) -> Bool {
        regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// The text names a credential, payment, identity or recovery secret.
    static func isSensitiveText(_ text: String?) -> Bool {
        guard let text, !text.isEmpty else { return false }
        return matches(folded, fold(text)) || matches(accented, prepare(text))
    }

    /// An AX element holds, or asks for, something private: secure/protected always; an input
    /// (or unknown) role with a sensitive label even while empty; any other role only while it
    /// shows a value under a sensitive label. A "Forgot password?" button is not sensitive.
    static func isSensitiveElement(role: String? = nil, subrole: String? = nil, title: String? = nil,
                                   description: String? = nil, help: String? = nil, identifier: String? = nil,
                                   valuePresent: Bool = false, placeholder: String? = nil,
                                   roleDescription: String? = nil, protected: Bool = false) -> Bool {
        let role = role ?? ""
        if protected || secureRoles.contains(role) || secureRoles.contains(subrole ?? "") { return true }
        let described = (roleDescription ?? "").lowercased()
        if described.contains("secure") && described.contains("text") { return true }
        let labels = [title, description, help, identifier, placeholder].compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: " | ")
        guard isSensitiveText(labels) else { return false }
        return role.isEmpty || inputRoles.contains(role) || valuePresent
    }

    /// A pointer or highlight payload: element fields may sit at the top level or under "element";
    /// the label counts as the element's title.
    static func isSensitive(payload: [String: Any]) -> Bool {
        let element = payload["element"] as? [String: Any] ?? [:]
        func text(_ key: String) -> String? { (element[key] ?? payload[key]) as? String }
        func flag(_ key: String) -> Bool {
            let v = element[key] ?? payload[key]
            return (v as? Bool) ?? ((v as? NSNumber)?.boolValue ?? false)
        }
        let title = [text("title"), payload["label"] as? String].compactMap { $0 }.joined(separator: " | ")
        return isSensitiveElement(role: text("role"), subrole: text("subrole"), title: title,
                                  description: text("description"), help: text("help"), identifier: text("identifier"),
                                  valuePresent: flag("value_present"), placeholder: text("placeholder"),
                                  roleDescription: text("role_description"), protected: flag("protected"))
    }
}
#endif
