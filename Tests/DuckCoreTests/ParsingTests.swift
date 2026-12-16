import XCTest
@testable import DuckCore

final class FTPReplyParserTests: XCTestCase {
    func testSingleLine() {
        var p = FTPReplyParser()
        XCTAssertEqual(p.feed("220 Welcome")?.code, 220)
    }

    func testMultiLine() {
        var p = FTPReplyParser()
        XCTAssertNil(p.feed("211-Features:"))
        XCTAssertNil(p.feed(" MLST type*;size*;"))
        XCTAssertNil(p.feed(" UTF8"))
        let r = p.feed("211 End")
        XCTAssertEqual(r?.code, 211)
        XCTAssertEqual(r?.lines.count, 4)
    }

    func testPassive() {
        let epsv = FTPReply(code: 229, lines: ["229 Entering Extended Passive Mode (|||6446|)"])
        XCTAssertEqual(FTPPassiveParser.epsvPort(epsv), 6446)
        let pasv = FTPReply(code: 227, lines: ["227 Entering Passive Mode (192,168,1,2,19,137)."])
        XCTAssertEqual(FTPPassiveParser.pasv(pasv)?.0, "192.168.1.2")
        XCTAssertEqual(FTPPassiveParser.pasv(pasv)?.1, 19 * 256 + 137)
    }

    func testPWD() {
        XCTAssertEqual(FTPPassiveParser.pwd(FTPReply(code: 257, lines: ["257 \"/home/a \"\"b\"\"\" is current"])), "/home/a \"b\"")
    }
}

final class FTPListParserTests: XCTestCase {
    func testMLSD() {
        let items = FTPListParser.parseMLSD([
            "type=cdir;modify=20240101000000; .",
            "type=dir;modify=20240102030405;perm=el; pub",
            "type=file;size=1024;modify=20240102030405; read me.txt",
        ], in: "/")
        XCTAssertEqual(items.count, 2)
        XCTAssertTrue(items[0].isDirectory)
        XCTAssertEqual(items[1].id, "/read me.txt")
        XCTAssertEqual(items[1].size, 1024)
        XCTAssertNotNil(items[1].modified)
    }

    func testUnixList() {
        let now = ISO8601DateFormatter().date(from: "2024-06-01T00:00:00Z")!
        let items = FTPListParser.parseLIST([
            "drwxr-xr-x    2 ftp      ftp          4096 Jan 15 10:30 pub",
            "-rw-r--r--    1 ftp      ftp      12345678 Dec 31  2020 file with  spaces.zip",
            "lrwxrwxrwx    1 owner        7 Mar  1 12:00 link -> target",
            "-rw-r--r--    1 ftp      ftp             1 Dec 01 10:00 future.txt",
        ], in: "/data", now: now)
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items[0].name, "pub")
        XCTAssertTrue(items[0].isDirectory)
        XCTAssertEqual(items[1].name, "file with  spaces.zip")
        XCTAssertEqual(items[1].size, 12345678)
        XCTAssertEqual(items[2].name, "link")
        XCTAssertEqual(items[2].contentType, "symlink")
        let year = Calendar(identifier: .gregorian).component(.year, from: items[3].modified!)
        XCTAssertEqual(year, 2023, "dates without a year in the future belong to last year")
    }

    func testWindowsList() {
        let items = FTPListParser.parseLIST([
            "01-15-24  10:30AM       <DIR>          My Folder",
            "01-15-24  10:31PM                 1234 a.txt",
        ], in: "/")
        XCTAssertEqual(items.count, 2)
        XCTAssertTrue(items[0].isDirectory)
        XCTAssertEqual(items[0].name, "My Folder")
        XCTAssertEqual(items[1].size, 1234)
    }
}

final class CoreTests: XCTestCase {
    func testPaths() {
        XCTAssertEqual(RemotePath.join("/", "a"), "/a")
        XCTAssertEqual(RemotePath.join("/a/", "b"), "/a/b")
        XCTAssertEqual(RemotePath.parent(of: "/a/b"), "/a")
        XCTAssertEqual(RemotePath.parent(of: "/a"), "/")
        XCTAssertFalse(RemotePath.isValidName("../x"))
        XCTAssertFalse(RemotePath.isValidName(".."))
        XCTAssertTrue(RemotePath.isValidName("報告.pdf"))
    }

    func testPKCE() {
        // Expected value computed independently with Python hashlib + urlsafe base64.
        XCTAssertEqual(PKCE.challenge(for: "dBjftJeZ4CVP-mJ92K27uhbUFU2bU5dXDsvPbDEnZhk"),
                       "ko7yhF4JD2cLw0r8sOpR8ylPYytFguK_aNOGnzDfFDo")
        XCTAssertEqual(PKCE.verifier().count, 43)
    }

    func testLoopbackParsing() {
        let ok = LoopbackServer.parse(request: "GET /oauth2callback?code=abc&state=s1 HTTP/1.1\r\nHost: x\r\n\r\n", expectedState: "s1")
        XCTAssertEqual(try ok?.get(), "abc")
        let bad = LoopbackServer.parse(request: "GET /oauth2callback?code=abc&state=zz HTTP/1.1\r\n", expectedState: "s1")
        XCTAssertThrowsError(try bad?.get())
        XCTAssertNil(LoopbackServer.parse(request: "GET /favicon.ico HTTP/1.1\r\n", expectedState: "s1"))
    }

    func testDropboxHeaderIsASCII() throws {
        let header = try asciiJSON(["path": "/文件/ü.txt"])
        XCTAssertTrue(header.allSatisfy { $0.isASCII })
        let decoded = try JSONSerialization.jsonObject(with: Data(header.utf8)) as? [String: String]
        XCTAssertEqual(decoded?["path"], "/文件/ü.txt")
    }

    func testAccountRoundTripAndSecrets() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let repo = AccountRepository(url: url)
        let a = Account(name: "", kind: .ftpsExplicit, host: "ftp.example.com", username: "me")
        try repo.save([a])
        XCTAssertEqual(repo.load(), [a])
        XCTAssertEqual(a.port, 21)
        XCTAssertEqual(a.displayName, "me@ftp.example.com")
        let store = MemorySecretStore()
        store.setPassword("pw", for: a.id)
        XCTAssertEqual(store.password(for: a.id), "pw")
        store.removeAll(for: a.id)
        XCTAssertNil(store.password(for: a.id))
    }

    func testPermissionString() {
        XCTAssertEqual(SFTPFileSystem.permissionString(0o040755), "drwxr-xr-x")
        XCTAssertEqual(SFTPFileSystem.permissionString(0o100644), "-rw-r--r--")
    }
}
