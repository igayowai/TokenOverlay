import Foundation

// Order-keeping JSON tree used by the telemetry code: OTLP/JSON bodies (System.Text.Json JsonDocument on Windows),
// the restart cache, and the Claude settings file (JsonNode with comments and trailing commas allowed). Numbers keep
// their source text, like JsonElement, so span nanoseconds are not rounded through Double.
indirect enum TelemetryJSON {
    struct Member {
        var key: String
        var value: TelemetryJSON
    }

    case object([Member])
    case array([TelemetryJSON])
    case string(String)
    case number(String)
    case bool(Bool)
    case null

    struct ParseError: Error, CustomStringConvertible {
        var description: String
    }

    /// JsonElement.TryGetProperty: when a key repeats, the last one is matched.
    subscript(key: String) -> TelemetryJSON? {
        guard case .object(let members) = self else { return nil }
        return members.last(where: { $0.key == key })?.value
    }

    var objectMembers: [Member]? {
        if case .object(let members) = self { return members }
        return nil
    }

    var arrayItems: [TelemetryJSON]? {
        if case .array(let items) = self { return items }
        return nil
    }

    var stringValue: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    var isObject: Bool { objectMembers != nil }

    // MARK: parsing

    /// Strict parse (JsonDocument.Parse defaults): no comments, no trailing commas, depth ≤ 64.
    static func parse(_ data: Data) throws -> TelemetryJSON {
        var parser = Parser(bytes: [UInt8](data), lenient: false, rejectDuplicateKeys: false)
        return try parser.document()
    }

    /// Settings parse (JsonNode.Parse with CommentHandling.Skip and AllowTrailingCommas). A key that repeats is an
    /// error, as JsonObject refuses it.
    static func parseLenient(_ text: String) throws -> TelemetryJSON {
        var parser = Parser(bytes: Array(text.utf8), lenient: true, rejectDuplicateKeys: true)
        return try parser.document()
    }

    private struct Parser {
        let bytes: [UInt8]
        let lenient: Bool
        let rejectDuplicateKeys: Bool
        var index = 0
        var depth = 0
        static let maxDepth = 64

        init(bytes: [UInt8], lenient: Bool, rejectDuplicateKeys: Bool) {
            self.bytes = bytes; self.lenient = lenient; self.rejectDuplicateKeys = rejectDuplicateKeys
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { index = 3 }
        }

        func fail(_ what: String) -> ParseError { ParseError(description: "\(what) at byte \(index)") }

        mutating func document() throws -> TelemetryJSON {
            try skipSpace()
            guard index < bytes.count else { throw fail("empty document") }
            let value = try parseValue()
            try skipSpace()
            guard index == bytes.count else { throw fail("text after the value") }
            return value
        }

        mutating func skipSpace() throws {
            while index < bytes.count {
                let byte = bytes[index]
                if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { index += 1; continue }
                if lenient && byte == 0x2F && index + 1 < bytes.count {
                    if bytes[index + 1] == 0x2F {
                        index += 2
                        while index < bytes.count && bytes[index] != 0x0A && bytes[index] != 0x0D { index += 1 }
                        continue
                    }
                    if bytes[index + 1] == 0x2A {
                        index += 2
                        var closed = false
                        while index + 1 < bytes.count {
                            if bytes[index] == 0x2A && bytes[index + 1] == 0x2F { index += 2; closed = true; break }
                            index += 1
                        }
                        if !closed { throw fail("unclosed comment") }
                        continue
                    }
                }
                return
            }
        }

        mutating func parseValue() throws -> TelemetryJSON {
            guard index < bytes.count else { throw fail("value expected") }
            switch bytes[index] {
            case 0x7B: return try parseObject()
            case 0x5B: return try parseArray()
            case 0x22: return .string(try parseString())
            case 0x74: try literal("true"); return .bool(true)
            case 0x66: try literal("false"); return .bool(false)
            case 0x6E: try literal("null"); return .null
            default: return .number(try parseNumber())
            }
        }

        mutating func literal(_ word: String) throws {
            let expected = Array(word.utf8)
            guard index + expected.count <= bytes.count, Array(bytes[index..<index + expected.count]) == expected else {
                throw fail("unexpected token")
            }
            index += expected.count
        }

        mutating func enter() throws {
            depth += 1
            if depth > Parser.maxDepth { throw fail("nesting deeper than 64") }
        }

        mutating func parseObject() throws -> TelemetryJSON {
            try enter()
            index += 1
            var members: [Member] = []
            var keys = Set<String>()
            try skipSpace()
            if index < bytes.count && bytes[index] == 0x7D { index += 1; depth -= 1; return .object(members) }
            while true {
                try skipSpace()
                guard index < bytes.count, bytes[index] == 0x22 else { throw fail("property name expected") }
                let key = try parseString()
                try skipSpace()
                guard index < bytes.count, bytes[index] == 0x3A else { throw fail("':' expected") }
                index += 1
                try skipSpace()
                let value = try parseValue()
                if rejectDuplicateKeys && !keys.insert(key).inserted { throw fail("duplicate property '\(key)'") }
                members.append(Member(key: key, value: value))
                try skipSpace()
                guard index < bytes.count else { throw fail("'}' expected") }
                if bytes[index] == 0x2C {
                    index += 1
                    try skipSpace()
                    if lenient && index < bytes.count && bytes[index] == 0x7D { index += 1; break }
                    continue
                }
                if bytes[index] == 0x7D { index += 1; break }
                throw fail("',' or '}' expected")
            }
            depth -= 1
            return .object(members)
        }

        mutating func parseArray() throws -> TelemetryJSON {
            try enter()
            index += 1
            var items: [TelemetryJSON] = []
            try skipSpace()
            if index < bytes.count && bytes[index] == 0x5D { index += 1; depth -= 1; return .array(items) }
            while true {
                try skipSpace()
                items.append(try parseValue())
                try skipSpace()
                guard index < bytes.count else { throw fail("']' expected") }
                if bytes[index] == 0x2C {
                    index += 1
                    try skipSpace()
                    if lenient && index < bytes.count && bytes[index] == 0x5D { index += 1; break }
                    continue
                }
                if bytes[index] == 0x5D { index += 1; break }
                throw fail("',' or ']' expected")
            }
            depth -= 1
            return .array(items)
        }

        mutating func parseString() throws -> String {
            index += 1 // opening quote
            let start = index
            // Fast path: no escapes.
            while index < bytes.count {
                let byte = bytes[index]
                if byte == 0x22 {
                    guard let text = String(bytes: bytes[start..<index], encoding: .utf8) else { throw fail("invalid UTF-8") }
                    index += 1
                    return text
                }
                if byte == 0x5C { break }
                if byte < 0x20 { throw fail("control character in string") }
                index += 1
            }
            var buffer = Array(bytes[start..<min(index, bytes.count)])
            while index < bytes.count {
                let byte = bytes[index]
                if byte == 0x22 {
                    guard let text = String(bytes: buffer, encoding: .utf8) else { throw fail("invalid UTF-8") }
                    index += 1
                    return text
                }
                if byte < 0x20 { throw fail("control character in string") }
                if byte != 0x5C { buffer.append(byte); index += 1; continue }
                index += 1
                guard index < bytes.count else { break }
                let escape = bytes[index]
                index += 1
                switch escape {
                case 0x22: buffer.append(0x22)
                case 0x5C: buffer.append(0x5C)
                case 0x2F: buffer.append(0x2F)
                case 0x62: buffer.append(0x08)
                case 0x66: buffer.append(0x0C)
                case 0x6E: buffer.append(0x0A)
                case 0x72: buffer.append(0x0D)
                case 0x74: buffer.append(0x09)
                case 0x75:
                    var scalar = try hex4()
                    if (0xD800...0xDBFF).contains(scalar), index + 1 < bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 {
                        let save = index
                        index += 2
                        let low = try hex4()
                        if (0xDC00...0xDFFF).contains(low) {
                            scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                        } else {
                            index = save
                        }
                    }
                    let unicode = Unicode.Scalar(scalar) ?? "\u{FFFD}"
                    buffer.append(contentsOf: Array(String(Character(unicode)).utf8))
                default:
                    throw fail("bad escape")
                }
            }
            throw fail("unterminated string")
        }

        mutating func hex4() throws -> UInt32 {
            guard index + 4 <= bytes.count else { throw fail("bad \\u escape") }
            var value: UInt32 = 0
            for _ in 0..<4 {
                let byte = bytes[index]
                let digit: UInt32
                switch byte {
                case 0x30...0x39: digit = UInt32(byte - 0x30)
                case 0x41...0x46: digit = UInt32(byte - 0x41 + 10)
                case 0x61...0x66: digit = UInt32(byte - 0x61 + 10)
                default: throw fail("bad \\u escape")
                }
                value = value * 16 + digit
                index += 1
            }
            return value
        }

        mutating func parseNumber() throws -> String {
            let start = index
            func digits() -> Int {
                let from = index
                while index < bytes.count, (0x30...0x39).contains(bytes[index]) { index += 1 }
                return index - from
            }
            if index < bytes.count && bytes[index] == 0x2D { index += 1 }
            guard index < bytes.count else { throw fail("number expected") }
            if bytes[index] == 0x30 {
                index += 1
            } else if digits() == 0 {
                throw fail("unexpected token")
            }
            if index < bytes.count && bytes[index] == 0x2E {
                index += 1
                if digits() == 0 { throw fail("digit expected") }
            }
            if index < bytes.count && (bytes[index] == 0x65 || bytes[index] == 0x45) {
                index += 1
                if index < bytes.count && (bytes[index] == 0x2B || bytes[index] == 0x2D) { index += 1 }
                if digits() == 0 { throw fail("digit expected") }
            }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }
    }

    // MARK: writing

    /// Compact text (JsonSerializer.Serialize).
    func compactText() -> String {
        var out = ""
        write(into: &out, indent: nil, level: 0)
        return out
    }

    /// Indented text (WriteIndented = true, relaxed escaping: non-ASCII kept as is).
    func indentedText() -> String {
        var out = ""
        write(into: &out, indent: "  ", level: 0)
        return out
    }

    private func write(into out: inout String, indent: String?, level: Int) {
        switch self {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .number(let raw): out += raw
        case .string(let text): TelemetryJSON.writeString(text, into: &out)
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            out += "["
            for (offset, item) in items.enumerated() {
                if offset > 0 { out += "," }
                if let indent { out += "\n" + String(repeating: indent, count: level + 1) }
                item.write(into: &out, indent: indent, level: level + 1)
            }
            if let indent { out += "\n" + String(repeating: indent, count: level) }
            out += "]"
        case .object(let members):
            if members.isEmpty { out += "{}"; return }
            out += "{"
            for (offset, member) in members.enumerated() {
                if offset > 0 { out += "," }
                if let indent { out += "\n" + String(repeating: indent, count: level + 1) }
                TelemetryJSON.writeString(member.key, into: &out)
                out += indent == nil ? ":" : ": "
                member.value.write(into: &out, indent: indent, level: level + 1)
            }
            if let indent { out += "\n" + String(repeating: indent, count: level) }
            out += "}"
        }
    }

    private static func writeString(_ text: String, into out: inout String) {
        out += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }

    // MARK: number helpers

    /// A JSON number written for a Double (JsonSerializer writes whole values without a fraction).
    static func number(_ value: Double) -> TelemetryJSON {
        if value.isFinite, value == value.rounded(), abs(value) < 1e15 { return .number(String(Int64(value))) }
        return .number(value.isFinite ? "\(value)" : "0")
    }

    static func number(_ value: Int64) -> TelemetryJSON { .number(String(value)) }
}
