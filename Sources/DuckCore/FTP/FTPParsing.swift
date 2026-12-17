import Foundation

/// A complete (possibly multi-line) FTP server reply.
public struct FTPReply: Equatable, Sendable {
    public let code: Int
    public let lines: [String]

    public var message: String {
        lines.map { line in
            line.count > 4 ? String(line.dropFirst(4)) : ""
        }.joined(separator: "\n")
    }

    public var isPositivePreliminary: Bool { (100..<200).contains(code) }
    public var isPositiveCompletion: Bool { (200..<300).contains(code) }
    public var isPositiveIntermediate: Bool { (300..<400).contains(code) }
}

/// Incremental reply parser: feed lines, get a reply when the terminating line arrives (RFC 959 §4.2).
public struct FTPReplyParser {
    private var pending: [String] = []
    private var code: Int?

    public init() {}

    public mutating func feed(_ line: String) -> FTPReply? {
        if code == nil {
            guard line.count >= 3, let c = Int(line.prefix(3)) else {
                // Garbage before a reply: ignore it.
                return nil
            }
            let separator = line.dropFirst(3).first
            if separator == "-" {
                code = c
                pending = [line]
                return nil
            }
            return FTPReply(code: c, lines: [line])
        }
        pending.append(line)
        if let c = code, line.hasPrefix(String(format: "%03d ", c)) || line == String(format: "%03d", c) {
            let reply = FTPReply(code: c, lines: pending)
            pending = []
            code = nil
            return reply
        }
        return nil
    }
}

public enum FTPPassiveParser {
    /// `229 Entering Extended Passive Mode (|||6446|)`
    public static func epsvPort(_ reply: FTPReply) -> Int? {
        guard let open = reply.message.firstIndex(of: "("), let close = reply.message.lastIndex(of: ")") else { return nil }
        let inner = reply.message[reply.message.index(after: open)..<close]
        let parts = inner.split(separator: "|", omittingEmptySubsequences: true)
        return parts.last.flatMap { Int($0) }
    }

    /// `227 Entering Passive Mode (h1,h2,h3,h4,p1,p2)` → (host, port)
    public static func pasv(_ reply: FTPReply) -> (String, Int)? {
        let text = reply.message
        let digits = text.split(whereSeparator: { !$0.isNumber && $0 != "," })
            .first(where: { $0.split(separator: ",").count == 6 })
        guard let digits else { return nil }
        let n = digits.split(separator: ",").compactMap { Int($0) }
        guard n.count == 6, n.allSatisfy({ (0...255).contains($0) }) else { return nil }
        return ("\(n[0]).\(n[1]).\(n[2]).\(n[3])", n[4] * 256 + n[5])
    }

    /// `257 "/home/user" is the current directory`
    public static func pwd(_ reply: FTPReply) -> String? {
        let text = reply.message
        guard let first = text.firstIndex(of: "\"") else { return nil }
        var result = ""
        var i = text.index(after: first)
        while i < text.endIndex {
            let c = text[i]
            if c == "\"" {
                let next = text.index(after: i)
                if next < text.endIndex, text[next] == "\"" { // "" is an escaped quote
                    result.append("\"")
                    i = text.index(after: next)
                    continue
                }
                return result
            }
            result.append(c)
            i = text.index(after: i)
        }
        return nil
    }
}

/// Parses directory listings: MLSD (RFC 3659), UNIX `ls -l` style and Windows/IIS style.
public enum FTPListParser {
    static let mlsdModify: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMddHHmmss"
        return f
    }()

    public static func parseMLSD(_ lines: [String], in directory: String) -> [RemoteItem] {
        lines.compactMap { line -> RemoteItem? in
            guard let space = line.firstIndex(of: " ") else { return nil }
            let factsPart = line[..<space]
            let name = String(line[line.index(after: space)...])
            var facts: [String: String] = [:]
            for fact in factsPart.split(separator: ";") {
                let kv = fact.split(separator: "=", maxSplits: 1)
                if kv.count == 2 { facts[kv[0].lowercased()] = String(kv[1]) }
            }
            let type = facts["type"]?.lowercased() ?? "file"
            if type == "cdir" || type == "pdir" || name == "." || name == ".." { return nil }
            let isDir = type == "dir"
            let modify = facts["modify"].flatMap { mlsdModify.date(from: String($0.prefix(14))) }
            return RemoteItem(id: RemotePath.join(directory, name), name: name, isDirectory: isDir,
                              size: facts["size"].flatMap { Int64($0) },
                              modified: modify,
                              permissions: facts["unix.mode"] ?? facts["perm"])
        }
    }

    static let months = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
                         "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]

    public static func parseLIST(_ lines: [String], in directory: String, now: Date = Date()) -> [RemoteItem] {
        lines.compactMap { line in
            parseUnix(line, in: directory, now: now) ?? parseWindows(line, in: directory)
        }
    }

    // perms [links] owner [group] size month day time|year name
    static let unixPattern = try! NSRegularExpression(pattern:
        #"^([\-dlbcps][rwxsStTl\-]{9})[+@.]?\s+(?:\d+\s+)?(\S+)\s+(?:(\S+)\s+)?(\d+)\s+([A-Za-z]{3})\s+(\d{1,2})\s+(\d{1,2}:\d{2}|\d{4})\s(.+)$"#)

    static func parseUnix(_ line: String, in directory: String, now: Date) -> RemoteItem? {
        let ns = line as NSString
        guard let m = unixPattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func group(_ i: Int) -> String? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        guard let perms = group(1), let sizeText = group(4), let monthText = group(5),
              let month = months[monthText.lowercased()], let day = group(6).flatMap({ Int($0) }),
              let timeOrYear = group(7), var name = group(8) else { return nil }
        let type = perms.first!
        if type == "l", let arrow = name.range(of: " -> ") { name = String(name[..<arrow.lowerBound]) }
        if name == "." || name == ".." || name.isEmpty { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        var comps = DateComponents()
        comps.month = month
        comps.day = day
        if timeOrYear.contains(":") {
            let hm = timeOrYear.split(separator: ":").compactMap { Int($0) }
            comps.hour = hm.first
            comps.minute = hm.count > 1 ? hm[1] : 0
            let year = calendar.component(.year, from: now)
            comps.year = year
            // Listings omit the year for dates within the last six months.
            if let d = calendar.date(from: comps), d > now.addingTimeInterval(86400 * 2) { comps.year = year - 1 }
        } else {
            comps.year = Int(timeOrYear)
        }
        let isDir = type == "d"
        return RemoteItem(id: RemotePath.join(directory, name), name: name, isDirectory: isDir,
                          size: isDir ? nil : Int64(sizeText),
                          modified: calendar.date(from: comps),
                          permissions: perms,
                          contentType: type == "l" ? RemoteItem.symlinkContentType : nil)
    }

    static func parseWindows(_ line: String, in directory: String) -> RemoteItem? {
        // 01-15-24  10:30AM       <DIR>          Folder name
        // 01-15-24  10:30AM              1234 file.txt
        let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard parts.count == 4 else { return nil }
        let date = parts[0], time = parts[1]
        guard date.split(separator: "-").count == 3 || date.split(separator: "/").count == 3,
              time.contains(":") else { return nil }
        let isDir = parts[2] == "<DIR>"
        let name = String(parts[3]).trimmingCharacters(in: .whitespaces)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = date.count == 8 ? "MM-dd-yy hh:mma" : "MM-dd-yyyy hh:mma"
        let modified = f.date(from: "\(date) \(time)")
        return RemoteItem(id: RemotePath.join(directory, name), name: name, isDirectory: isDir,
                          size: isDir ? nil : Int64(parts[2]), modified: modified)
    }
}
