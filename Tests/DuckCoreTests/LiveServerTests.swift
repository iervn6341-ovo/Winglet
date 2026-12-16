import XCTest
@testable import DuckCore

/// Runs against the public read-only demo server test.rebex.net. Opt in with DUCK_LIVE=1.
final class LiveServerTests: XCTestCase {
    final class PrintSink: TranscriptSink, @unchecked Sendable {
        func log(_ direction: TranscriptDirection, _ line: String) { print("  [\(direction)] \(line)") }
    }
    let sink = PrintSink()

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DUCK_LIVE"] == "1", "set DUCK_LIVE=1")
    }

    func exercise(_ fs: RemoteFileSystem) async throws {
        try await fs.connect()
        let items = try await fs.list(fs.home)
        XCTAssertFalse(items.isEmpty)
        guard let readme = items.first(where: { $0.name == "readme.txt" }) else { return XCTFail("readme.txt missing: \(items.map(\.name))") }
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: local) }
        try await fs.download(readme, to: local, progress: { _ in })
        let text = try String(contentsOf: local, encoding: .utf8)
        XCTAssertTrue(text.contains("Rebex"), text)
        if let pub = items.first(where: { $0.isDirectory && $0.name == "pub" }) {
            let inner = try await fs.list(pub)
            XCTAssertFalse(inner.isEmpty)
        }
        await fs.disconnect()
    }

    func account(_ kind: ConnectionKind) -> (Account, MemorySecretStore) {
        let a = Account(kind: kind, host: "test.rebex.net", username: "demo")
        let s = MemorySecretStore()
        s.setPassword("password", for: a.id)
        return (a, s)
    }

    func testFTP() async throws {
        let (a, s) = account(.ftp)
        try await exercise(FTPFileSystem(account: a, password: s.password(for: a.id)!, transcript: sink))
    }

    func testFTPSExplicit() async throws {
        let (a, s) = account(.ftpsExplicit)
        try await exercise(FTPFileSystem(account: a, password: s.password(for: a.id)!, transcript: sink))
    }

    func testFTPSImplicit() async throws {
        let (a, s) = account(.ftpsImplicit)
        try await exercise(FTPFileSystem(account: a, password: s.password(for: a.id)!, transcript: sink))
    }

    func testSFTP() async throws {
        let (a, s) = account(.sftp)
        let hostKeys = HostKeyStore(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try await exercise(SFTPFileSystem(account: a, secrets: s, hostKeys: hostKeys,
                                          hostKeyPrompt: { _, _, fp, _ in print("  trust \(fp)"); return true },
                                          transcript: sink))
        XCTAssertNotNil(hostKeys.fingerprint(host: "test.rebex.net", port: 22))
    }
}
