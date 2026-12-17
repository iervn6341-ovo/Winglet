import XCTest
@testable import DuckCore

final class CredentialStoreTests: XCTestCase {
    let id = UUID()

    func testKeychainEnabledSavesToKeychain() {
        let keychain = MemorySecretStore()
        let store = CredentialStore(keychain: keychain, useKeychain: true)
        store.setPassword("s3cret", for: id)
        XCTAssertEqual(keychain.read("\(id.uuidString).password"), Data("s3cret".utf8))
        XCTAssertEqual(store.password(for: id), "s3cret")
        XCTAssertTrue(store.hasSavedPassword(for: id))
    }

    func testKeychainDisabledKeepsPasswordInMemoryOnly() {
        let keychain = MemorySecretStore()
        keychain.write("\(id.uuidString).password", Data("old".utf8))
        let store = CredentialStore(keychain: keychain, useKeychain: false)
        XCTAssertNil(store.password(for: id), "saved passwords are not read while the Keychain is off")
        store.setPassword("typed", for: id)
        XCTAssertEqual(store.password(for: id), "typed")
        XCTAssertEqual(keychain.read("\(id.uuidString).password"), Data("old".utf8), "Keychain is not written")
    }

    func testRememberForSessionRemovesSavedCopy() {
        let keychain = MemorySecretStore()
        let store = CredentialStore(keychain: keychain)
        store.setPassword("saved", for: id)
        store.rememberForSession("typed", for: id)
        XCTAssertNil(keychain.read("\(id.uuidString).password"))
        XCTAssertEqual(store.password(for: id), "typed")
    }

    func testTryingAPasswordLeavesKeychainUntilApplied() {
        let keychain = MemorySecretStore()
        let store = CredentialStore(keychain: keychain)
        store.setPassword("saved", for: id)
        store.useForSession("attempt", for: id)
        XCTAssertEqual(store.password(for: id), "attempt")
        store.forgetSession(for: id)
        XCTAssertEqual(store.password(for: id), "saved")
    }

    func testOAuthTokensAlwaysUseKeychain() {
        let keychain = MemorySecretStore()
        let store = CredentialStore(keychain: keychain, useKeychain: false)
        store.write("\(id.uuidString).oauth", Data("token".utf8))
        XCTAssertEqual(keychain.read("\(id.uuidString).oauth"), Data("token".utf8))
    }

    func testOldAccountsDecodeAsSaved() throws {
        let json = #"{"id":"\#(id.uuidString)","name":"","kind":"ftp","host":"h","port":21,"username":"u","sshAuthentication":"password","privateKeyPath":"","initialPath":"","cloudIdentity":""}"#
        let account = try JSONDecoder().decode(Account.self, from: Data(json.utf8))
        XCTAssertTrue(account.savePassword)
        let roundTrip = try JSONDecoder().decode(Account.self, from: JSONEncoder().encode(Account(kind: .ftp, savePassword: false)))
        XCTAssertFalse(roundTrip.savePassword)
    }

    func testPromptOnlyForCredentialErrors() {
        let ftp = Account(kind: .ftp, host: "h", username: "u")
        XCTAssertTrue(ftp.needsPasswordToConnect)
        XCTAssertTrue(ftp.shouldPromptForPassword(after: DuckError.authenticationFailed("530")))
        XCTAssertFalse(ftp.shouldPromptForPassword(after: DuckError.protocolError("timeout")))
        XCTAssertFalse(Account(kind: .ftp, host: "h").needsPasswordToConnect, "anonymous FTP")
        let key = Account(kind: .sftp, host: "h", username: "u", sshAuthentication: .privateKey)
        XCTAssertFalse(key.needsPasswordToConnect)
        XCTAssertTrue(key.shouldPromptForPassword(after: DuckError.passphraseRequired("x")))
        XCTAssertFalse(key.shouldPromptForPassword(after: DuckError.authenticationFailed("rejected")))
        XCTAssertFalse(Account(kind: .dropbox).shouldPromptForPassword(after: DuckError.authenticationFailed("x")))
    }

    func testPasswordAndPassphraseAreSeparate() {
        let keychain = MemorySecretStore()
        let store = CredentialStore(keychain: keychain, useKeychain: true)
        store.setSecret("login", .password, for: id)
        XCTAssertNil(store.secret(.passphrase, for: id), "the login password is not the key passphrase")
        store.setSecret("unlock", .passphrase, for: id)
        XCTAssertEqual(store.password(for: id), "login")
        XCTAssertEqual(store.secret(.passphrase, for: id), "unlock")
        XCTAssertEqual(keychain.read("\(id.uuidString).passphrase"), Data("unlock".utf8))

        store.useForSession("attempt", .passphrase, for: id)
        XCTAssertEqual(store.secret(.passphrase, for: id), "attempt")
        XCTAssertEqual(store.password(for: id), "login", "a passphrase attempt leaves the password alone")
        store.rememberForSession("typed", .passphrase, for: id)
        XCTAssertNil(keychain.read("\(id.uuidString).passphrase"))
        XCTAssertEqual(keychain.read("\(id.uuidString).password"), Data("login".utf8))

        store.setSecret("unlock", .passphrase, for: id)
        store.removeAll(for: id)
        XCTAssertNil(keychain.read("\(id.uuidString).password"))
        XCTAssertNil(keychain.read("\(id.uuidString).passphrase"))
    }

    func testPassphraseFollowsKeychainSetting() {
        let keychain = MemorySecretStore()
        let store = CredentialStore(keychain: keychain, useKeychain: false)
        store.setSecret("unlock", .passphrase, for: id)
        XCTAssertNil(keychain.read("\(id.uuidString).passphrase"), "not saved while the Keychain is off")
        XCTAssertEqual(store.secret(.passphrase, for: id), "unlock")
    }

    func testSecretKindFollowsAuthentication() {
        XCTAssertEqual(Account(kind: .sftp, sshAuthentication: .password).secretKind, .password)
        XCTAssertEqual(Account(kind: .sftp, sshAuthentication: .privateKey).secretKind, .passphrase)
        XCTAssertEqual(Account(kind: .ftp, sshAuthentication: .privateKey).secretKind, .password)
    }

    func testPrivateKeyPathIsOptional() {
        var key = Account(kind: .sftp, host: "h", username: "u", sshAuthentication: .privateKey)
        XCTAssertNil(key.validationMessage, "an empty path falls back to the default keys")
        let home = ("~" as NSString).expandingTildeInPath
        XCTAssertEqual(key.resolvedPrivateKeyPath { $0 == home + "/.ssh/id_rsa" }, home + "/.ssh/id_rsa")
        XCTAssertEqual(key.resolvedPrivateKeyPath { _ in true }, home + "/.ssh/id_ed25519", "ed25519 first")
        XCTAssertNil(key.resolvedPrivateKeyPath { _ in false })
        key.privateKeyPath = "~/keys/server"
        XCTAssertEqual(key.resolvedPrivateKeyPath { _ in false }, home + "/keys/server", "a chosen key is used as is")
    }
}
