import Foundation

public struct EmailAddress: Codable, Sendable, Equatable, Hashable {
    public var name: String
    public var address: String

    public init(name: String, address: String) {
        self.name = name
        self.address = address
    }

    public var label: String { name.isEmpty ? address : name }

    static func list(_ value: String?) -> [EmailAddress] {
        guard let value else { return [] }
        return MIME.split(value, on: ",").compactMap { entry in
            let entry = entry.trimmingCharacters(in: .whitespaces)
            if let open = entry.lastIndex(of: "<"), let close = entry.lastIndex(of: ">"), open < close {
                let address = String(entry[entry.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
                let name = MIME.words(MIME.unquote(String(entry[..<open]).trimmingCharacters(in: .whitespaces)))
                return address.contains("@") ? EmailAddress(name: name, address: address.lowercased()) : nil
            }
            let address = entry.split(separator: ":").last.map(String.init) ?? entry
            let bare = address.trimmingCharacters(in: CharacterSet(charactersIn: " ;"))
            return bare.contains("@") ? EmailAddress(name: "", address: bare.lowercased()) : nil
        }
    }
}

public struct Email: Sendable, Equatable {
    public var from: EmailAddress?
    public var to: [EmailAddress] = []
    public var cc: [EmailAddress] = []
    public var subject = ""
    public var date: Date?
    public var messageID = ""
    public var text = ""
    public var attachments: [String] = []
    public var isBulk = false

    public init(raw: Data) {
        let part = MIMEPart(raw: raw)
        from = EmailAddress.list(part.headers["from"]).first
        to = EmailAddress.list(part.headers["to"])
        cc = EmailAddress.list(part.headers["cc"])
        subject = MIME.words(part.headers["subject"] ?? "").trimmingCharacters(in: .whitespaces)
        date = part.headers["date"].flatMap(MIME.date)
        messageID = (part.headers["message-id"] ?? "").trimmingCharacters(in: .whitespaces)
        isBulk = Self.isBulk(part.headers, from: from)
        var found = MIMEPart.Found()
        part.collect(into: &found)
        text = Self.ownWords(found.plain.first ?? found.html.first.map(MIME.plain) ?? "")
        attachments = found.files
    }

    static func isBulk(_ headers: [String: String], from: EmailAddress?) -> Bool {
        if headers["list-unsubscribe"] != nil || headers["list-id"] != nil { return true }
        if let precedence = headers["precedence"]?.lowercased().trimmingCharacters(in: .whitespaces),
            ["bulk", "list", "junk"].contains(precedence)
        {
            return true
        }
        if let auto = headers["auto-submitted"]?.lowercased().trimmingCharacters(in: .whitespaces), auto != "no" {
            return true
        }
        let local = from?.address.split(separator: "@").first.map(String.init) ?? ""
        return local.wholeMatch(of: #/^(no-?reply|do-?not-?reply|mailer-daemon|notifications?|bounces?)([+.\-].*)?$/#)
            != nil
    }

    static func ownWords(_ body: String) -> String {
        let lines = body.components(separatedBy: .newlines).filter { !$0.isEmpty }
        var kept: [String] = []
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "--" || trimmed.hasPrefix("-----Original Message") || trimmed.hasPrefix("________________") {
                break
            }
            if trimmed.hasPrefix("On ") {
                let next =
                    index + 1 < lines.count ? lines[index + 1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                if trimmed.hasSuffix("wrote:") || next.hasSuffix("wrote:") { break }
            }
            if trimmed.hasPrefix(">") || trimmed.isEmpty { continue }
            kept.append(trimmed)
        }
        return kept.joined(separator: "\n")
    }
}

struct MIMEPart {
    struct Found {
        var plain: [String] = []
        var html: [String] = []
        var files: [String] = []
    }

    var headers: [String: String] = [:]
    var body = Data()

    init(raw: Data) {
        let text = MIME.latin(raw)
        let end = text.range(of: "\r\n\r\n") ?? text.range(of: "\n\n")
        let head = end.map { String(text[..<$0.lowerBound]) } ?? text
        let headBytes = Data(head.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
        let readable = String(data: headBytes, encoding: .utf8) ?? head
        headers = MIME.headers(readable)
        body = end.map { MIME.bytes(String(text[$0.upperBound...])) } ?? Data()
    }

    func collect(into found: inout Found) {
        let (type, params) = MIME.parameters(headers["content-type"] ?? "text/plain")
        let (disposition, dispositionParams) = MIME.parameters(headers["content-disposition"] ?? "")
        let file = (dispositionParams["filename"] ?? params["name"]).map(MIME.words)
        if type.hasPrefix("multipart/"), let boundary = params["boundary"] {
            for child in MIME.parts(of: body, boundary: boundary) { MIMEPart(raw: child).collect(into: &found) }
            return
        }
        if type == "message/rfc822" {
            MIMEPart(raw: decoded).collect(into: &found)
            return
        }
        if disposition == "attachment" || (file != nil && !type.hasPrefix("text/")) {
            if let file { found.files.append(file) }
            return
        }
        if type == "text/plain" {
            found.plain.append(MIME.string(decoded, charset: params["charset"]))
        } else if type == "text/html" {
            found.html.append(MIME.string(decoded, charset: params["charset"]))
        }
    }

    private var decoded: Data {
        switch (headers["content-transfer-encoding"] ?? "").lowercased().trimmingCharacters(in: .whitespaces) {
        case "base64": Data(base64Encoded: MIME.latin(body), options: .ignoreUnknownCharacters) ?? Data()
        case "quoted-printable": MIME.quotedPrintable(body)
        default: body
        }
    }
}

enum MIME {
    static func latin(_ data: Data) -> String { String(data.map { Character(Unicode.Scalar($0)) }) }

    static func bytes(_ text: String) -> Data { Data(text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }) }

    static func headers(_ text: String) -> [String: String] {
        var unfolded: [String] = []
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if let first = line.first, first == " " || first == "\t", !unfolded.isEmpty {
                unfolded[unfolded.count - 1] += " " + line.trimmingCharacters(in: .whitespaces)
            } else {
                unfolded.append(line)
            }
        }
        var headers: [String: String] = [:]
        for line in unfolded {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            if headers[name] == nil {
                headers[name] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return headers
    }

    static func parameters(_ value: String) -> (String, [String: String]) {
        let pieces = split(value, on: ";")
        let main = (pieces.first ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        var params: [String: String] = [:]
        for piece in pieces.dropFirst() {
            guard let equals = piece.firstIndex(of: "=") else { continue }
            let key = piece[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            params[key] = unquote(String(piece[piece.index(after: equals)...]).trimmingCharacters(in: .whitespaces))
        }
        return (main, params)
    }

    static func split(_ value: String, on separator: Character) -> [String] {
        var pieces: [String] = []
        var current = ""
        var inQuotes = false
        var angle = 0
        var escaped = false
        for character in value {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            switch character {
            case "\\" where inQuotes: escaped = true
            case "\"": inQuotes.toggle()
            case "<" where !inQuotes: angle += 1
            case ">" where !inQuotes: angle = max(0, angle - 1)
            case separator where !inQuotes && angle == 0:
                pieces.append(current)
                current = ""
                continue
            default: break
            }
            current.append(character)
        }
        pieces.append(current)
        return pieces
    }

    static func unquote(_ value: String) -> String {
        guard value.count >= 2, value.first == "\"", value.last == "\"" else { return value }
        return String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    static func parts(of body: Data, boundary: String) -> [Data] {
        var parts: [Data] = []
        var current: [String]?
        for line in latin(body).components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r \t"))
            if trimmed == "--\(boundary)--" {
                if let current { parts.append(bytes(current.joined(separator: "\n"))) }
                return parts
            }
            if trimmed == "--\(boundary)" {
                if let current { parts.append(bytes(current.joined(separator: "\n"))) }
                current = []
            } else {
                current?.append(line)
            }
        }
        if let current { parts.append(bytes(current.joined(separator: "\n"))) }
        return parts
    }

    static func quotedPrintable(_ data: Data) -> Data {
        var out = Data()
        let bytes = [UInt8](data)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "=") {
                if index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "\n") {
                    index += 2
                    continue
                }
                if index + 2 < bytes.count, bytes[index + 1] == UInt8(ascii: "\r"),
                    bytes[index + 2] == UInt8(ascii: "\n")
                {
                    index += 3
                    continue
                }
                if index + 2 < bytes.count,
                    let value = UInt8(String(decoding: bytes[(index + 1)...(index + 2)], as: UTF8.self), radix: 16)
                {
                    out.append(value)
                    index += 3
                    continue
                }
            }
            out.append(byte)
            index += 1
        }
        return out
    }

    static func string(_ data: Data, charset: String?) -> String {
        if let charset, let encoding = encoding(charset), let text = String(data: data, encoding: encoding) {
            return text
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? latin(data)
    }

    static func encoding(_ name: String) -> String.Encoding? {
        let found = CFStringConvertIANACharSetNameToEncoding(name.trimmingCharacters(in: .whitespaces) as CFString)
        guard found != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(found))
    }

    static func words(_ value: String) -> String {
        var out = ""
        var rest = Substring(value)
        var lastWasWord = false
        while let match = rest.firstMatch(of: #/=\?([^?\s]+)\?([BbQq])\?([^?\s]*)\?=/#) {
            let between = rest[..<match.range.lowerBound]
            if !(lastWasWord && between.allSatisfy(\.isWhitespace)) { out += between }
            let charset = String(match.1).split(separator: "*").first.map(String.init) ?? "utf-8"
            let payload = String(match.3)
            let data =
                match.2.lowercased() == "b"
                ? Data(base64Encoded: payload, options: .ignoreUnknownCharacters) ?? Data()
                : quotedPrintable(Data(payload.replacingOccurrences(of: "_", with: " ").utf8))
            out += string(data, charset: charset)
            rest = rest[match.range.upperBound...]
            lastWasWord = true
        }
        return out + rest
    }

    private static let dateFormats = [
        "EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z",
        "EEE, d MMM yyyy HH:mm:ss zzz",
        "d MMM yyyy HH:mm:ss zzz",
    ]

    static func date(_ value: String) -> Date? {
        let plain = value.replacing(#/\([^)]*\)/#, with: "").trimmingCharacters(in: .whitespaces)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in dateFormats {
            formatter.dateFormat = format
            if let date = formatter.date(from: plain) { return date }
        }
        return nil
    }

    static func plain(_ html: String) -> String {
        var text = html.replacing(#/(?is)<(style|script|head)\b.*?</\1\s*>/#, with: "")
        text = text.replacing(#/(?i)<br\s*/?>|</(p|div|tr|li|h[1-6])\s*>/#, with: "\n")
        text = text.replacing(#/<[^>]*>/#, with: "")
        let entities = ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"]
        for (entity, character) in entities { text = text.replacingOccurrences(of: entity, with: character) }
        text = text.replacing(#/&#(x?)([0-9A-Fa-f]+);/#) { match in
            UInt32(String(match.2), radix: match.1.isEmpty ? 10 : 16).flatMap(Unicode.Scalar.init)
                .map { String(Character($0)) } ?? ""
        }
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        return text.components(separatedBy: "\n")
            .map { $0.replacing(#/\s+/#, with: " ").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
