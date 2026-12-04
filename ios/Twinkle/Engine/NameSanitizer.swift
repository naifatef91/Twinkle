import Foundation

/// The one place that decides what a peer-supplied file name or folder path may look like
/// (same rules as the Android app's NameSanitizer).
///
/// Blocked: path traversal ("..", a leading "/" or "\"), control characters, and the invisible
/// bidirectional controls that disguise extensions. Preserved: Arabic and every other letter, digit,
/// emoji and punctuation.
enum NameSanitizer {
    static let maxName = 255
    static let maxPath = 1024
    static let maxDepth = 24
    private static let maxExtension = 16
    private static let reserved: Set<Character> = ["\\", "/", ":", "*", "?", "\"", "<", ">", "|"]

    /// A single file name: never a path, never empty, at most 255 characters and 255 UTF-8 bytes.
    static func fileName(_ raw: String) -> String {
        let last = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let cleaned = clean(last)
        return (cleaned.isEmpty || cleaned == "." || cleaned == "..") ? "file" : clip(cleaned)
    }

    /// A relative folder path of safe segments joined by "/", or "" when nothing safe remains.
    static func relativePath(_ raw: String) -> String {
        var out: [String] = []
        var total = 0
        for piece in raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }) {
            let seg = clean(String(piece))
            if seg.isEmpty || seg == "." || seg == ".." { continue }
            let safe = clip(seg)
            let cost = safe.count + (out.isEmpty ? 0 : 1)
            if out.count >= maxDepth || total + cost > maxPath { break }
            out.append(safe)
            total += cost
        }
        return out.joined(separator: "/")
    }

    /// A peer-chosen device name made safe to show: no control or bidi characters, whitespace collapsed.
    static func displayLabel(_ raw: String, max: Int = 40) -> String {
        var scalars = String.UnicodeScalarView()
        for s in raw.unicodeScalars where !isControlOrBidi(s) { scalars.append(s) }
        let collapsed = String(scalars)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return String(collapsed.prefix(max)).trimmingCharacters(in: .whitespaces)
    }

    private static func clean(_ s: String) -> String {
        var scalars = String.UnicodeScalarView()
        for sc in s.unicodeScalars where !isControlOrBidi(sc) {
            if reserved.contains(Character(sc)) { scalars.append("_") } else { scalars.append(sc) }
        }
        var out = String(scalars).trimmingCharacters(in: .whitespaces)
        while let last = out.last, last == "." || last == " " { out.removeLast() }
        return out
    }

    private static func isControlOrBidi(_ s: Unicode.Scalar) -> Bool {
        let n = s.value
        return n < 0x20 || n == 0x7F || (0x80...0x9F).contains(n) ||
            (0x202A...0x202E).contains(n) || (0x2066...0x2069).contains(n) ||
            n == 0x200E || n == 0x200F || n == 0x061C ||
            n == 0x200B || n == 0xFEFF || n == 0x2028 || n == 0x2029
    }

    private static func fits(_ s: String) -> Bool { s.count <= maxName && s.utf8.count <= maxName }

    /// Cut to the limits without splitting a character, keeping a short extension intact.
    private static func clip(_ name: String) -> String {
        if fits(name) { return name }
        var ext = ""
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            let candidate = String(name[dot...])
            if candidate.count <= maxExtension { ext = candidate }
        }
        var stem = String(name.dropLast(ext.count))
        while !stem.isEmpty && !fits(stem + ext) { stem.removeLast() }
        while let last = stem.last, last == "." || last == " " { stem.removeLast() }
        return (stem.isEmpty ? "file" : stem) + ext
    }
}
