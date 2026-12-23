import Foundation

/// Takes private details out of a line before it goes into a log.
public enum LogText {
    public static func clean(_ text: String) -> String {
        var text = text.replacingOccurrences(of: "\n", with: " ")
        for (pattern, replacement) in [
            (#"(https?://[^\s?#"<>]*)[?#][^\s"<>]*"#, "$1?[cut]"), // Web addresses can carry codes after the question mark.
            (#"[\w.+-]+@[\w-]+(\.[\w-]+)+"#, "[email]"),
            (#"(?i)\b(bearer|token|cookie|password|dsid|altdsid)(["']?\s*[=:]\s*["']?)[^\s,;"']+"#, "$1$2[cut]"),
            (#"[A-Za-z0-9_\-+/=]{40,}(\.[A-Za-z0-9_\-+/=]+)*"#, "[long]"),
            (#"\b\d{8,}\b"#, "[number]"),
        ] { text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression) }
        return text
    }
}
