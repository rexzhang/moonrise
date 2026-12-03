import XCTest
@testable import MoonRiseCore

final class SunshineSyncTests: XCTestCase {
    /// 逐槽目标键值含 sunshine_name（屏名，Moonlight 端对外显示）与完整隔离键集。
    func testInstanceTargetValuesContainIsolationKeyset() {
        let slotID = UUID()
        let display = DisplayConfig(
            id: slotID, slotNumber: 1, name: "Moon 1", width: 2560, height: 1600,
            refreshRate: 60, sunshinePort: InstanceConf.PortAllocator.firstPort)
        let values = InstanceConf.targetValues(for: display, outputName: 3, audioDisabled: false)
        XCTAssertEqual(values["sunshine_name"], "Moon 1")
        XCTAssertEqual(values["output_name"], "3")
        XCTAssertEqual(values["stream_audio"], "enabled")
        XCTAssertEqual(values["port"], String(InstanceConf.PortAllocator.firstPort))
        XCTAssertEqual(values["file_state"], InstanceConf.credentialsFileURL(for: slotID).path)
        XCTAssertEqual(values["credentials_file"], values["file_state"])
        XCTAssertEqual(values["file_apps"], InstanceConf.appsFileURL(for: slotID).path)
        XCTAssertEqual(values["system_tray"], "disabled")
        XCTAssertEqual(values["cert"], InstanceConf.credentialsDirectory(for: slotID)
            .appendingPathComponent("cacert.pem").path)
    }

    /// 音频开关落到实例 conf 键（值变才重启该实例）。
    func testInstanceTargetValuesRespectAudioSwitch() {
        let display = DisplayConfig(
            slotNumber: 1, name: "Moon 1", width: 2560, height: 1600,
            refreshRate: 60, sunshinePort: InstanceConf.PortAllocator.firstPort)
        let enabled = InstanceConf.targetValues(for: display, outputName: 3, audioDisabled: false)
        let disabled = InstanceConf.targetValues(for: display, outputName: 3, audioDisabled: true)
        XCTAssertEqual(enabled["stream_audio"], "enabled")
        XCTAssertEqual(disabled["stream_audio"], "disabled")
    }

    /// syncInstance：缺失代建 + 幂等（二次同步 unchanged）。
    func testSyncInstanceCreatesThenIdempotent() throws {
        let slotID = UUID()
        let display = DisplayConfig(
            id: slotID, slotNumber: 1, name: "Moon 1", width: 2560, height: 1600,
            refreshRate: 60, sunshinePort: 48_089)
        defer { try? FileManager.default.removeItem(at: InstanceConf.directory(for: slotID)) }
        let first = try SunshineSync.syncInstance(display: display, outputName: 7, audioDisabled: true)
        XCTAssertEqual(first, .synced)
        let second = try SunshineSync.syncInstance(display: display, outputName: 7, audioDisabled: true)
        XCTAssertEqual(second, .unchanged)
        let confURL = InstanceConf.confURL(for: slotID)
        let text = try String(contentsOf: confURL, encoding: .utf8)
        XCTAssertEqual(ConfFile.readValue(in: text, key: "output_name"), "7")
    }
}
