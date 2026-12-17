import Foundation

/// Thread-safe cancellation flag shared between a Swift task and blocking socket code.
public final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    public init() {}
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    public func cancel() { lock.lock(); value = true; lock.unlock() }
}

/// A pair of CFStreams to one TCP endpoint, used synchronously from a background thread.
/// CFStreams are used (rather than Network.framework) because FTPS needs to upgrade an
/// already-open plain connection to TLS after `AUTH TLS`.
final class SocketStreams {
    let host: String
    let port: Int
    let input: InputStream
    let output: OutputStream
    var timeout: TimeInterval
    let cancel: CancellationFlag

    init(host: String, port: Int, timeout: TimeInterval, cancel: CancellationFlag) throws {
        var i: InputStream?
        var o: OutputStream?
        Stream.getStreamsToHost(withName: host, port: port, inputStream: &i, outputStream: &o)
        guard let i, let o else { throw DuckError.connectionFailed(Self.checkDetails(host, port, nil)) }
        self.host = host
        self.port = port
        self.input = i
        self.output = o
        self.timeout = timeout
        self.cancel = cancel
    }

    /// Starts TLS on the streams. `sessionID` lets several connections share one TLS session:
    /// FTPS servers commonly require the data connection to resume the control connection's session.
    func enableTLS(peerName: String, sessionID: String? = nil) {
        let settings: [String: Any] = [kCFStreamSSLPeerName as String: peerName]
        for stream in [input, output] as [Stream] {
            stream.setProperty(StreamSocketSecurityLevel.negotiatedSSL.rawValue, forKey: .socketSecurityLevelKey)
            stream.setProperty(settings, forKey: Stream.PropertyKey(kCFStreamPropertySSLSettings as String))
        }
        guard let sessionID else { return }
        // Configure the Secure Transport context the stream will handshake with so that
        // connections sharing `sessionID` resume one TLS session.
        if let value = CFReadStreamCopyProperty(input as CFReadStream, CFStreamPropertyKey(kCFStreamPropertySSLContext)) {
            let context = value as! SSLContext
            let id = Array(sessionID.utf8)
            _ = id.withUnsafeBytes { SSLSetPeerID(context, $0.baseAddress, id.count) }
        }
    }

    func open() throws {
        input.open()
        output.open()
        let deadline = Date().addingTimeInterval(timeout)
        do {
            while input.streamStatus == .opening || output.streamStatus == .opening || input.streamStatus == .notOpen {
                try checkAlive()
                if Date() > deadline { throw DuckError.protocolError("連線逾時") }
                usleep(2_000)
            }
            try checkAlive()
        } catch DuckError.protocolError(let reason) {
            let streamError = input.streamError ?? output.streamError
            throw DuckError.connectionFailed(Self.checkDetails(host, port, streamError.map(NetworkErrorText.describe) ?? reason))
        }
    }

    static func checkDetails(_ host: String, _ port: Int, _ reason: String?) -> String {
        "無法連線到 \(host):\(port)。請確認主機名稱、連接埠與網路連線。" + (reason.map { "（\($0)）" } ?? "")
    }

    func close() {
        input.close()
        output.close()
    }

    private func checkAlive() throws {
        if cancel.isCancelled { throw DuckError.cancelled }
        for stream in [input, output] as [Stream] where stream.streamStatus == .error {
            throw DuckError.protocolError(stream.streamError?.localizedDescription ?? "連線錯誤")
        }
    }

    /// Reads whatever is available, waiting up to `timeout`. Returns 0 at end of stream.
    func read(into buffer: inout [UInt8]) throws -> Int {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            try checkAlive()
            switch input.streamStatus {
            case .atEnd, .closed: return 0
            default: break
            }
            if input.hasBytesAvailable {
                let n = input.read(&buffer, maxLength: buffer.count)
                if n < 0 { throw DuckError.protocolError(input.streamError?.localizedDescription ?? "讀取失敗") }
                return n
            }
            if Date() > deadline { throw DuckError.protocolError("等待伺服器回應逾時") }
            usleep(1_000)
        }
    }

    func write(_ data: Data) throws {
        var offset = 0
        var deadline = Date().addingTimeInterval(timeout)
        let bytes = [UInt8](data)
        while offset < bytes.count {
            try checkAlive()
            if output.hasSpaceAvailable {
                let n = bytes.withUnsafeBufferPointer { ptr in
                    output.write(ptr.baseAddress!.advanced(by: offset), maxLength: bytes.count - offset)
                }
                if n < 0 { throw DuckError.protocolError(output.streamError?.localizedDescription ?? "寫入失敗") }
                offset += n
                deadline = Date().addingTimeInterval(timeout)
            } else {
                if Date() > deadline { throw DuckError.protocolError("傳送資料逾時") }
                usleep(1_000)
            }
        }
    }
}

public enum FTPSecurity: Sendable {
    case none, explicit, implicit
}

/// Synchronous FTP control connection (RFC 959, 2228, 2428, 3659).
final class FTPConnection {
    let host: String
    let port: Int
    let security: FTPSecurity
    let cancel: CancellationFlag
    weak var transcript: TranscriptSink?
    private var control: SocketStreams?
    private var lineBuffer: [UInt8] = []
    private(set) var features: Set<String> = []
    var timeout: TimeInterval = 30
    /// Shared by the control and data connections for TLS session resumption.
    private let tlsSessionID = "ftps-" + UUID().uuidString

    init(host: String, port: Int, security: FTPSecurity, cancel: CancellationFlag, transcript: TranscriptSink?) {
        self.host = host
        self.port = port
        self.security = security
        self.cancel = cancel
        self.transcript = transcript
    }

    var supportsMLSD: Bool { features.contains("MLST") || features.contains("MLSD") }

    // MARK: Session

    func connect(username: String, password: String) throws {
        let streams = try SocketStreams(host: host, port: port, timeout: timeout, cancel: cancel)
        if security == .implicit { streams.enableTLS(peerName: host, sessionID: tlsSessionID) }
        try streams.open()
        control = streams
        let greeting = try readReply()
        guard greeting.code == 220 else { throw DuckError.server(code: greeting.code, message: greeting.message) }

        if security == .explicit {
            let auth = try command("AUTH TLS")
            guard auth.code == 234 else {
                throw DuckError.server(code: auth.code, message: "伺服器不支援 AUTH TLS：\(auth.message)")
            }
            streams.enableTLS(peerName: host, sessionID: tlsSessionID)
        }

        let user = username.isEmpty ? "anonymous" : username
        let pass = username.isEmpty && password.isEmpty ? "anonymous@example.invalid" : password
        var reply = try command("USER \(user)")
        if reply.code == 331 || reply.code == 332 {
            reply = try command("PASS \(pass)", redacted: "PASS ********")
        }
        guard reply.code == 230 || reply.code == 202 else {
            throw DuckError.authenticationFailed(reply.message)
        }

        if security != .none {
            _ = try command("PBSZ 0")
            let prot = try command("PROT P")
            guard prot.isPositiveCompletion else { throw DuckError.server(code: prot.code, message: prot.message) }
        }

        let feat = try command("FEAT")
        if feat.isPositiveCompletion {
            features = Set(feat.lines.dropFirst().compactMap { line -> String? in
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("211") { return nil }
                return t.split(separator: " ").first.map { $0.uppercased() }
            })
        }
        if features.contains("UTF8") { _ = try? command("OPTS UTF8 ON") }
        _ = try command("TYPE I")
    }

    func close() {
        if control != nil { _ = try? command("QUIT") }
        control?.close()
        control = nil
    }

    var isOpen: Bool {
        guard let c = control else { return false }
        return c.input.streamStatus == .open && c.output.streamStatus == .open
    }

    // MARK: Commands

    @discardableResult
    func command(_ line: String, redacted: String? = nil) throws -> FTPReply {
        guard let control else { throw DuckError.notConnected }
        transcript?.log(.request, redacted ?? line)
        try control.write(Data((line + "\r\n").utf8))
        return try readReply()
    }

    func readReply() throws -> FTPReply {
        var parser = FTPReplyParser()
        while true {
            let line = try readLine()
            transcript?.log(.response, line)
            if let reply = parser.feed(line) { return reply }
        }
    }

    private func readLine() throws -> String {
        guard let control else { throw DuckError.notConnected }
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            if let nl = lineBuffer.firstIndex(of: 0x0A) {
                var lineBytes = Array(lineBuffer[..<nl])
                lineBuffer.removeSubrange(...nl)
                if lineBytes.last == 0x0D { lineBytes.removeLast() }
                return String(decoding: lineBytes, as: UTF8.self)
            }
            let n = try control.read(into: &chunk)
            if n == 0 { throw DuckError.protocolError("伺服器關閉了連線") }
            lineBuffer.append(contentsOf: chunk[..<n])
        }
    }

    func expect(_ line: String, _ accepted: ClosedRange<Int> = 200...299) throws -> FTPReply {
        let reply = try command(line)
        guard accepted.contains(reply.code) else { throw DuckError.server(code: reply.code, message: reply.message) }
        return reply
    }

    func pwd() throws -> String {
        let reply = try expect("PWD")
        return FTPPassiveParser.pwd(reply) ?? "/"
    }

    // MARK: Data connections

    private func openPassive() throws -> SocketStreams {
        var target: (String, Int)?
        let epsv = try command("EPSV")
        if epsv.code == 229, let port = FTPPassiveParser.epsvPort(epsv) {
            target = (host, port)
        } else {
            let pasv = try command("PASV")
            guard pasv.code == 227, let parsed = FTPPassiveParser.pasv(pasv) else {
                throw DuckError.server(code: pasv.code, message: pasv.message)
            }
            // Use the control host instead of the announced address (servers behind NAT often send private IPs).
            target = (host, parsed.1)
        }
        let data = try SocketStreams(host: target!.0, port: target!.1, timeout: timeout, cancel: cancel)
        if security != .none { data.enableTLS(peerName: host, sessionID: tlsSessionID) }
        try data.open()
        return data
    }

    /// Runs a data transfer command. `body` reads from / writes to the data streams.
    func transfer(_ commandLine: String, body: (SocketStreams) throws -> Void) throws {
        let data = try openPassive()
        defer { data.close() }
        let start = try command(commandLine)
        guard start.isPositivePreliminary || start.isPositiveCompletion else {
            throw DuckError.server(code: start.code, message: start.message)
        }
        do {
            try body(data)
        } catch {
            data.close()
            if case DuckError.cancelled = error { _ = try? command("ABOR") }
            throw error
        }
        data.close()
        if start.isPositivePreliminary {
            let done = try readReply()
            guard done.isPositiveCompletion else { throw DuckError.server(code: done.code, message: done.message) }
        }
    }

    /// Whether the server takes `LIST -a`. Like Cyberduck (`ftp.command.lista`), `-a` is tried first
    /// because many servers (vsftpd, for one) leave dotfiles out of a plain `LIST`; a server that
    /// rejects it gets plain `LIST` from then on.
    private var listAllAccepted = true

    func listLines(_ path: String) throws -> (lines: [String], machine: Bool) {
        let machine = supportsMLSD
        if !machine && listAllAccepted {
            do {
                return (try listing("LIST -a \(path)"), false)
            } catch DuckError.server(let code, _) where (500...504).contains(code) {
                listAllAccepted = false
            }
        }
        return (try listing(machine ? "MLSD \(path)" : "LIST \(path)"), machine)
    }

    private func listing(_ commandLine: String) throws -> [String] {
        var collected: [UInt8] = []
        try transfer(commandLine) { data in
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = try data.read(into: &chunk)
                if n == 0 { break }
                collected.append(contentsOf: chunk[..<n])
            }
        }
        let text = String(decoding: collected, as: UTF8.self)
        let lines = text.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
            .filter { !$0.isEmpty && !$0.hasPrefix("total ") }
        return lines
    }
}
