import XCTest
@testable import MoonRiseCore

final class DefaultSunshineResetTests: XCTestCase {
    private func tempConfURL() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("sunshine.conf")
    }

    /// 文件不存在 → unchanged 且不创建文件。
    func testMissingFileIsUnchangedWithoutCreating() throws {
        let url = tempConfURL()
        let outcome = try DefaultSunshineReset.perform(at: url)
        XCTAssertEqual(outcome, .unchanged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    /// 仅移除 output_name，其余字节与文件权限保留。
    func testRemovesOutputNameKeepsBytesAndPermissions() throws {
        let url = tempConfURL()
        let original = "# 注释\nport = 47989\noutput_name = 2\nlocale = zh\n"
        try original.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        let outcome = try DefaultSunshineReset.perform(at: url)
        XCTAssertEqual(outcome, .changed)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(text, "# 注释\nport = 47989\nlocale = zh\n")
        XCTAssertNil(ConfFile.readValue(in: text, key: "output_name"))
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
    }

    /// 无生效键 → unchanged，文件内容不动。
    func testNoEffectiveKeyIsUnchanged() throws {
        let url = tempConfURL()
        let original = "port = 47989\n# output_name = 3\n"
        try original.write(to: url, atomically: true, encoding: .utf8)
        let outcome = try DefaultSunshineReset.perform(at: url)
        XCTAssertEqual(outcome, .unchanged)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), original)
    }

    /// 符号链接 → 抛错停止（不跟随链接写入目标文件）。
    func testSymlinkIsRejected() throws {
        let url = tempConfURL()
        let target = url.deletingLastPathComponent().appendingPathComponent("real.conf")
        try "output_name = 1\n".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)

        XCTAssertThrowsError(try DefaultSunshineReset.perform(at: url))
        // 目标文件未被改动
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "output_name = 1\n")
    }

    /// 重复键全部移除。
    func testDuplicateKeysAllRemoved() throws {
        let url = tempConfURL()
        try "output_name = 1\nkeep = a\noutput_name = 2\n".write(to: url, atomically: true, encoding: .utf8)
        let outcome = try DefaultSunshineReset.perform(at: url)
        XCTAssertEqual(outcome, .changed)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "keep = a\n")
    }
}
