import XCTest
@testable import MoonRiseCore

final class ConfFileTests: XCTestCase {
    func testAppendWhenKeyMissing() {
        let original = """
        # sunshine.conf
        port = 47989
        min_log_level = info
        """
        let (result, output) = ConfFile.setValue(in: original, key: "output_name", value: "30")
        XCTAssertEqual(result, .changed)
        XCTAssertTrue(output.hasSuffix("\noutput_name = 30\n"))
        XCTAssertTrue(output.contains("port = 47989"))
    }

    func testReplaceKeepsOtherLines() {
        let original = """
        # 注释
        output_name = 3
        min_log_level = info
        """
        let (result, output) = ConfFile.setValue(in: original, key: "output_name", value: "30")
        XCTAssertEqual(result, .changed)
        XCTAssertTrue(output.contains("output_name = 30"))
        XCTAssertFalse(output.contains("output_name = 3\nmin"), "旧值行应被替换")
        XCTAssertTrue(output.contains("# 注释"))
        XCTAssertTrue(output.contains("min_log_level = info"))
    }

    func testUnchangedWhenValueMatches() {
        let original = "output_name = 30\nmin_log_level = info\n"
        let (result, output) = ConfFile.setValue(in: original, key: "output_name", value: "30")
        XCTAssertEqual(result, .unchanged)
        XCTAssertEqual(output, original)
    }

    func testSkipsCommentedKey() {
        let original = "# output_name = 3\n"
        let (result, output) = ConfFile.setValue(in: original, key: "output_name", value: "30")
        XCTAssertEqual(result, .changed)
        XCTAssertTrue(output.hasSuffix("# output_name = 3\noutput_name = 30\n"))
    }

    func testReadValue() {
        let text = "  # x\n  output_name =  42  \nport=1\n"
        XCTAssertEqual(ConfFile.readValue(in: text, key: "output_name"), "42")
        XCTAssertEqual(ConfFile.readValue(in: text, key: "port"), "1")
        XCTAssertNil(ConfFile.readValue(in: text, key: "missing"))
        XCTAssertNil(ConfFile.readValue(in: "# output_name = 3\n", key: "output_name"))
    }

    // MARK: - removeValue（重置默认屏幕选择用）

    /// 仅移除生效行：注释、相似键、其他键逐字节保留。
    func testRemoveValueDeletesOnlyEffectiveLines() {
        let original = "# output_name = 9\nport = 47989\noutput_name_x = 1\noutput_name = 3\nmin_log_level = info\n"
        let (result, output) = ConfFile.removeValue(in: original, key: "output_name")
        XCTAssertEqual(result, .changed)
        XCTAssertEqual(output, "# output_name = 9\nport = 47989\noutput_name_x = 1\nmin_log_level = info\n")
    }

    /// 重复键全删，剩余字节完全一致。
    func testRemoveValueDuplicateKeysAllGone() {
        let original = "a = 1\noutput_name = 3\n\noutput_name = 4\nb = 2\n"
        let (result, output) = ConfFile.removeValue(in: original, key: "output_name")
        XCTAssertEqual(result, .changed)
        XCTAssertEqual(output, "a = 1\n\nb = 2\n")
    }

    /// 末尾无换行、缩进行（缩进随行删除；保留行的换行字节原样保留）。
    func testRemoveValueKeepsTrailingBytesAsIs() {
        let original = "output_name = 1\nkeep = x\n  output_name = 2"
        let (result, output) = ConfFile.removeValue(in: original, key: "output_name")
        XCTAssertEqual(result, .changed)
        XCTAssertEqual(output, "keep = x\n")
    }

    /// CRLF 文件：保留其余行的 \r。
    func testRemoveValuePreservesCRLFOnKeptLines() {
        let original = "keep = a\r\noutput_name = 3\r\nkeep2 = b\r\n"
        let (result, output) = ConfFile.removeValue(in: original, key: "output_name")
        XCTAssertEqual(result, .changed)
        XCTAssertEqual(output, "keep = a\r\nkeep2 = b\r\n")
    }

    /// 无生效键 → unchanged，文本原样返回。
    func testRemoveValueUnchangedWhenKeyAbsent() {
        let original = "port = 1\n# output_name = 9\n"
        let (result, output) = ConfFile.removeValue(in: original, key: "output_name")
        XCTAssertEqual(result, .unchanged)
        XCTAssertEqual(output, original)
    }
}

final class SyncValuesTests: XCTestCase {
    func testMultiKeySyncIdempotentAndPartialChange() throws {        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let conf = dir.appendingPathComponent("sunshine.conf")
        try "locale = zh\n".write(to: conf, atomically: true, encoding: .utf8)

        // 首次：追加两个键
        XCTAssertEqual(try ConfFile.syncValues(configPath: conf.path, values: ["output_name": "43", "stream_audio": "disabled"]), .changed)
        let text1 = try String(contentsOf: conf, encoding: .utf8)
        XCTAssertTrue(text1.contains("output_name = 43"))
        XCTAssertTrue(text1.contains("stream_audio = disabled"))
        XCTAssertTrue(text1.contains("locale = zh"))

        // 幂等：相同值不写盘
        XCTAssertEqual(try ConfFile.syncValues(configPath: conf.path, values: ["output_name": "43", "stream_audio": "disabled"]), .unchanged)

        // 单键变化：仅改该键
        XCTAssertEqual(try ConfFile.syncValues(configPath: conf.path, values: ["output_name": "43", "stream_audio": "enabled"]), .changed)
        XCTAssertEqual(ConfFile.readValue(in: try String(contentsOf: conf, encoding: .utf8), key: "stream_audio"), "enabled")
        XCTAssertEqual(ConfFile.readValue(in: try String(contentsOf: conf, encoding: .utf8), key: "output_name"), "43")

        // 配置缺失报错
        let missing = dir.appendingPathComponent("nope.conf")
        XCTAssertThrowsError(try ConfFile.syncValues(configPath: missing.path, values: ["k": "v"]))
    }

    func testCreatesIfMissingProvisionsInstanceConf() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let conf = dir.appendingPathComponent("sunshine.conf")

        // 缺失代建：首行标注 MoonRise 管理，键全部写入
        XCTAssertEqual(try ConfFile.syncValues(configPath: conf.path, values: ["port": "48189", "output_name": "43"], createsIfMissing: true), .changed)
        let text = try String(contentsOf: conf, encoding: .utf8)
        XCTAssertTrue(text.contains("MoonRise"))
        XCTAssertTrue(text.contains("port = 48189"))
        XCTAssertTrue(text.contains("output_name = 43"))

        // 幂等
        XCTAssertEqual(try ConfFile.syncValues(configPath: conf.path, values: ["port": "48189", "output_name": "43"], createsIfMissing: true), .unchanged)

        // 单键更新保留其余内容
        XCTAssertEqual(try ConfFile.syncValues(configPath: conf.path, values: ["port": "48289"], createsIfMissing: true), .changed)
        let updated = try String(contentsOf: conf, encoding: .utf8)
        XCTAssertTrue(updated.contains("port = 48289"))
        XCTAssertTrue(updated.contains("output_name = 43"))
    }
}
