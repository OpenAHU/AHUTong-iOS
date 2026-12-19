import Foundation

/// Decode data literals only. Never run scripts from an academic page.
enum AcademicPageData {
    static func object(named name: String, in html: String) throws -> Data {
        let key = NSRegularExpression.escapedPattern(for: name)
        let pattern = #"(?i)\b\#(key)\s*[=:]\s*(?:[\{\[]|JSON\.parse\(\s*['"])"#
        guard let range = html.range(of: pattern, options: .regularExpression) else {
            throw CampusWebError.invalidResponse
        }
        let start = html.index(before: range.upperBound)
        let chars = Array(html[start...])
        if let delimiter = chars.first, delimiter != "{", delimiter != "[" {
            var escaped = false
            for i in chars.indices.dropFirst() {
                if escaped { escaped = false }
                else if chars[i] == "\\" { escaped = true }
                else if chars[i] == delimiter {
                    guard chars.dropFirst(i + 1).first(where: { !$0.isWhitespace }) == ")" else {
                        throw CampusWebError.invalidResponse
                    }
                    let encoded = try normalized(Array(chars[0...i]))
                    let json = try JSONDecoder().decode(String.self, from: encoded)
                    return Data(json.utf8)
                }
            }
            throw CampusWebError.invalidResponse
        }
        var depth = 0
        var quote: Character?
        var escaped = false
        var end: Int?
        for (i, ch) in chars.enumerated() {
            if let q = quote {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == q { quote = nil }
                continue
            }
            if ch == "\"" || ch == "'" { quote = ch }
            else if ch == "{" || ch == "[" { depth += 1 }
            else if ch == "}" || ch == "]" { depth -= 1; if depth == 0 { end = i; break } }
        }
        guard let end else { throw CampusWebError.invalidResponse }
        return try normalized(Array(chars[0...end]))
    }

    private static func normalized(_ literal: [Character]) throws -> Data {
        var json = ""
        json.reserveCapacity(literal.count + 512)
        var i = 0
        while i < literal.count {
            let c = literal[i]
            if c == "'" || c == "\"" {
                let delimiter = c
                var value = ""
                i += 1
                var closed = false
                while i < literal.count {
                    let v = literal[i]; i += 1
                    if v == delimiter { closed = true; break }
                    if v == "\\", i < literal.count {
                        let next = literal[i]; i += 1
                        switch next {
                        case "'": value += "'"
                        case "\"": value += "\""
                        case "\\": value += "\\"
                        case "n": value += "\n"
                        case "r": value += "\r"
                        case "t": value += "\t"
                        case "b": value += "\u{8}"
                        case "f": value += "\u{c}"
                        case "/": value += "/"
                        case "x":
                            guard i + 2 <= literal.count,
                                  let byte = UInt8(String(literal[i..<i+2]), radix: 16) else { throw CampusWebError.invalidResponse }
                            value.unicodeScalars.append(UnicodeScalar(byte))
                            i += 2
                        case "u":
                            guard i + 4 <= literal.count, let first = UInt32(String(literal[i..<i+4]), radix: 16) else { throw CampusWebError.invalidResponse }
                            i += 4
                            let scalar: UInt32
                            if (0xD800...0xDBFF).contains(first) {
                                guard i + 6 <= literal.count, literal[i] == "\\", literal[i+1] == "u",
                                      let second = UInt32(String(literal[i+2..<i+6]), radix: 16), (0xDC00...0xDFFF).contains(second) else { throw CampusWebError.invalidResponse }
                                scalar = 0x10000 + (first - 0xD800) * 1024 + second - 0xDC00; i += 6
                            } else { scalar = first }
                            guard let unicode = UnicodeScalar(scalar) else { throw CampusWebError.invalidResponse }
                            value.unicodeScalars.append(unicode)
                        default: throw CampusWebError.invalidResponse
                        }
                    } else { value.append(v) }
                }
                guard closed else { throw CampusWebError.invalidResponse }
                json += String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
            } else if c.isLetter || c == "$" || c == "_" {
                let tokenStart = i
                while i < literal.count && (literal[i].isLetter || literal[i].isNumber || literal[i] == "$" || literal[i] == "_") { i += 1 }
                let token = String(literal[tokenStart..<i])
                var lookahead = i
                while lookahead < literal.count && literal[lookahead].isWhitespace { lookahead += 1 }
                if lookahead < literal.count && literal[lookahead] == ":" {
                    json += String(decoding: try JSONEncoder().encode(token), as: UTF8.self)
                } else if token == "undefined" { json += "null" }
                else if ["true", "false", "null"].contains(token) { json += token }
                else { throw CampusWebError.invalidResponse }
            } else { json.append(c); i += 1 }
        }
        return Data(json.utf8)
    }
}

/// The academic service returns numbers both as JSON numbers and as quoted strings.
struct AcademicScalar: Decodable, Sendable {
    let text: String
    var number: Double? {
        guard let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), value.isFinite else { return nil }
        return value
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let string = try? value.decode(String.self) { text = string }
        else if let integer = try? value.decode(Int.self) { text = String(integer) }
        else { text = String(try value.decode(Double.self)) }
    }
}
