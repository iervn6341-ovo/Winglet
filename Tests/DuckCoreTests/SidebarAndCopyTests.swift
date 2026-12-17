import XCTest
@testable import DuckCore

final class SidebarAndCopyTests: XCTestCase {
    private func make(_ names: [String], group: String = "") -> [Account] {
        names.map { Account(name: $0, kind: .sftp, host: "h", group: group) }
    }

    private func names(_ list: [Account]) -> [String] { list.map(\.name) }

    func testOrderedPutsUngroupedFirstThenGroupsInOrder() {
        let list = make(["a"], group: "Work") + make(["b"]) + make(["c"], group: "Home") + make(["d"], group: "Gone")
        let ordered = SidebarOrdering.ordered(list, groups: ["Home", "Work"])
        // "Gone" no longer exists, so "d" is listed with the ungrouped accounts.
        XCTAssertEqual(names(ordered), ["b", "d", "c", "a"])
    }

    func testDraggingDownGoesAfterAndUpGoesBefore() {
        let list = make(["a", "b", "c"])
        let down = SidebarOrdering.move(list[0].id, to: .account(list[1].id), in: list, groups: [])
        XCTAssertEqual(names(down), ["b", "a", "c"])
        let up = SidebarOrdering.move(list[2].id, to: .account(list[0].id), in: list, groups: [])
        XCTAssertEqual(names(up), ["c", "a", "b"])
    }

    func testMovingOntoAnotherGroupsRowJoinsThatGroup() {
        let list = make(["a", "b"]) + make(["x", "y"], group: "Work")
        let moved = SidebarOrdering.move(list[0].id, to: .account(list[3].id), in: list, groups: ["Work"])
        XCTAssertEqual(names(moved), ["b", "x", "a", "y"])
        XCTAssertEqual(moved.first { $0.name == "a" }?.group, "Work")
    }

    func testMovingIntoAnEmptyGroupAndBackOut() {
        let list = make(["a", "b"])
        let inGroup = SidebarOrdering.move(list[0].id, to: .groupEnd("Empty"), in: list, groups: ["Empty"])
        XCTAssertEqual(names(inGroup), ["b", "a"])
        XCTAssertEqual(inGroup.last?.group, "Empty")
        let out = SidebarOrdering.move(list[0].id, to: .groupStart(""), in: inGroup, groups: ["Empty"])
        XCTAssertEqual(names(out), ["a", "b"])
        XCTAssertEqual(out.first?.group, "")
    }

    func testUniqueGroupNames() {
        XCTAssertEqual(SidebarOrdering.uniqueName("新群組", in: []), "新群組")
        XCTAssertEqual(SidebarOrdering.uniqueName("新群組", in: ["新群組", "新群組 2"]), "新群組 3")
        XCTAssertEqual(SidebarOrdering.uniqueName("  ", in: []), "新群組")
    }

    func testAccountsWithoutGroupStillDecode() throws {
        let account = Account(name: "a", kind: .ftp, host: "h")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(account)) as! [String: Any]
        json.removeValue(forKey: "group")
        let decoded = try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.group, "")
    }

    func testCopyNamesFollowFinder() {
        XCTAssertEqual(RemoteCopy.copyName(for: "a.txt", isDirectory: false, existing: []), "a.txt")
        XCTAssertEqual(RemoteCopy.copyName(for: "a.txt", isDirectory: false, existing: ["a.txt"]), "a 拷貝.txt")
        XCTAssertEqual(RemoteCopy.copyName(for: "a.txt", isDirectory: false, existing: ["a.txt", "a 拷貝.txt"]), "a 拷貝 2.txt")
        XCTAssertEqual(RemoteCopy.copyName(for: "v1.2", isDirectory: true, existing: ["v1.2"]), "v1.2 拷貝")
    }
}

final class RemotePathAncestryTests: XCTestCase {
    func testAncestryStartsAtRoot() {
        let home = RemoteItem(id: "/home/ubuntu", name: "ubuntu", isDirectory: true)
        XCTAssertEqual(RemotePath.ancestry(of: home).map(\.id), ["/", "/home", "/home/ubuntu"])
        XCTAssertEqual(RemotePath.ancestry(of: home).map(\.name), ["/", "home", "ubuntu"])
        let root = RemoteItem(id: "/", name: "/", isDirectory: true)
        XCTAssertEqual(RemotePath.ancestry(of: root).map(\.id), ["/"])
    }
}
