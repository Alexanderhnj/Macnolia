import Foundation

/// Makes release-notes HTML safe to show in the notes view, which also has JavaScript off and a
/// Content-Security-Policy that loads nothing but HTTPS images. Belt and braces: scripts,
/// frames, forms, embeds, styles that load things, event handlers and javascript: links are
/// all removed here, so the page is plain formatted text with pictures.
public enum NotesHTML {
    static let dropWithContent = ["script", "style", "iframe", "frame", "frameset", "object", "embed", "applet", "noscript",
                                  "template", "svg", "math", "form", "select", "textarea", "button", "head", "title", "nav",
                                  "header", "footer", "aside", "video", "audio", "canvas"]
    static let dropTagOnly = ["meta", "link", "base", "input", "html", "body", "!doctype", "source", "track", "param"]

    public static func sanitize(_ html: String, limit: Int = 400_000) -> String {
        var s = String(html.prefix(limit))
        // Only the body when a whole page came in.
        if let body = s.range(of: #"(?is)<body[^>]*>(.*)</body>"#, options: .regularExpression) {
            s = String(s[body]).replacingOccurrences(of: #"(?is)^<body[^>]*>|</body>$"#, with: "", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: #"(?s)<!--.*?-->"#, with: "", options: .regularExpression)
        for tag in dropWithContent {
            s = s.replacingOccurrences(of: "(?is)<\(tag)\\b[^>]*>.*?</\(tag)\\s*>", with: "", options: .regularExpression)
            s = s.replacingOccurrences(of: "(?is)<\(tag)\\b[^>]*/?>", with: "", options: .regularExpression)
        }
        for tag in dropTagOnly {
            s = s.replacingOccurrences(of: "(?is)</?\(NSRegularExpression.escapedPattern(for: tag))\\b[^>]*>", with: "",
                                       options: .regularExpression)
        }
        // Event handlers and inline styles (which could load remote fonts or images).
        s = s.replacingOccurrences(of: #"(?is)\s(on[a-z]+|style|srcset|formaction|xlink:href)\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#,
                                   with: "", options: .regularExpression)
        // Links and images: HTTPS (or relative, resolved against the HTTPS page) only.
        s = s.replacingOccurrences(of: #"(?is)\s(href|src)\s*=\s*("|')\s*(javascript|vbscript|data|file|http):[^"']*("|')"#,
                                   with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?is)\s(href|src)\s*=\s*(javascript|vbscript|data|file|http):[^\s>]*"#,
                                   with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Plain text (App Store notes) as simple HTML paragraphs.
    public static func fromPlainText(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        var out = "", inList = false
        for raw in escaped.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let marker = ["• ", "- ", "* ", "– "].first(where: line.hasPrefix) {
                if !inList { out += "<ul>"; inList = true }
                out += "<li>\(line.dropFirst(marker.count))</li>"
            } else {
                if inList { out += "</ul>"; inList = false }
                out += "<p>\(line)</p>"
            }
        }
        if inList { out += "</ul>" }
        return out
    }

    /// Whether the notes have any picture worth the rich view.
    public static func hasImages(_ html: String) -> Bool {
        html.range(of: #"(?i)<img\b[^>]*\ssrc\s*="#, options: .regularExpression) != nil
    }
}
