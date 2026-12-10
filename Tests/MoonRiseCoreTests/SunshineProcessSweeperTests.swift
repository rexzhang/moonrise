import XCTest
@testable import MoonRiseCore

final class SunshineProcessSweeperTests: XCTestCase {
    // 测试用的路径与 pid 字面量集中定义
    private let managedRoot = "/Users/test/.config/moonrise/sunshine-instances"
    private let selfPID: Int32 = 100
    private let managedPID: Int32 = 201
    private let otherPID: Int32 = 202
    private let externalPath = "/opt/homebrew/bin/sunshine"
    private let brewSlotID = "AAAA"
    private let bundleSlotID = "BBBB"
    private let cnSlotID = "中文 空格"
    private var runningManagedPIDs: Set<Int32> { [managedPID] }

    private func classify(_ path: String, pid: Int32) -> SunshineProcessInfo.Kind? {
        SunshineProcessSweeper.classify(
            executablePath: path, pid: pid, selfPID: selfPID,
            managedRoot: managedRoot, runningManagedPIDs: runningManagedPIDs)
    }

    private func slotPath(_ slot: String, _ relative: String) -> String {
        "\(managedRoot)/\(slot)/\(relative)"
    }

    // MARK: - 分类

    func testExternalSunshineIsListed() {
        XCTAssertEqual(classify(externalPath, pid: otherPID), .external)
    }

    func testBrewLayoutUnderManagedRootIsOrphan() {
        XCTAssertEqual(
            classify(slotPath(brewSlotID, "bin/sunshine"), pid: otherPID), .orphanedManaged)
    }

    func testBundleLayoutUnderManagedRootIsOrphan() {
        // 官方 .app 内可执行文件名为 Sunshine（大写）
        XCTAssertEqual(
            classify(slotPath(bundleSlotID, "bin/Sunshine.app/Contents/MacOS/Sunshine"), pid: otherPID),
            .orphanedManaged)
    }

    func testExternalAppBundleIsExternal() {
        XCTAssertEqual(
            classify("/Applications/Sunshine.app/Contents/MacOS/Sunshine", pid: otherPID),
            .external)
    }

    func testRunningManagedInstanceExcluded() {
        XCTAssertNil(classify(slotPath(brewSlotID, "bin/sunshine"), pid: managedPID))
        XCTAssertNil(classify(externalPath, pid: managedPID))
    }

    func testSelfExcluded() {
        XCTAssertNil(classify(externalPath, pid: selfPID))
    }

    func testNonSunshineExecutableRejected() {
        XCTAssertNil(classify("/usr/local/bin/not-sunshine", pid: otherPID))
        XCTAssertNil(classify(slotPath(brewSlotID, "bin/sunshiner"), pid: otherPID))
    }

    func testTrailingSlashRootStillMatches() {
        let kind = SunshineProcessSweeper.classify(
            executablePath: slotPath(brewSlotID, "bin/sunshine"), pid: otherPID, selfPID: selfPID,
            managedRoot: managedRoot + "/", runningManagedPIDs: runningManagedPIDs)
        XCTAssertEqual(kind, .orphanedManaged)
    }

    func testPathWithSpacesAndChineseCharacters() {
        XCTAssertEqual(
            classify(slotPath(cnSlotID, "bin/sunshine"), pid: otherPID), .orphanedManaged)
    }

    func testDotSegmentsNormalized() {
        let path = "\(managedRoot)/\(brewSlotID)/../\(brewSlotID)/bin/sunshine"
        XCTAssertEqual(classify(path, pid: otherPID), .orphanedManaged)
    }

    // MARK: - 结束

    private func spawn(_ path: String, _ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try process.run()
        return process
    }

    func testTerminateGraceful() throws {
        let process = try spawn("/bin/sleep", ["5"])
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        let pid = process.processIdentifier
        let path = try XCTUnwrap(SunshineProcessSweeper.executablePath(of: pid))
        XCTAssertEqual(
            SunshineProcessSweeper.terminate(pid: pid, expectedPath: path, graceSeconds: 2),
            .graceful)
        process.waitUntilExit()
        XCTAssertFalse(process.isRunning)
    }

    /// 屏蔽 SIGTERM 的常驻 shell（循环避免被 exec 优化成单个 sleep）。
    /// 启动后稍等，确保 trap 已安装（否则 SIGTERM 会在 trap 生效前结束进程）。
    private func spawnSigtermIgnoringProcess() throws -> Process {
        let process = try spawn("/bin/sh", ["-c", "trap '' TERM; while true; do sleep 0.2; done"])
        Thread.sleep(forTimeInterval: 0.3)
        return process
    }

    func testTerminateEscalatesWhenSigtermIgnored() throws {
        let process = try spawnSigtermIgnoringProcess()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        let pid = process.processIdentifier
        let path = try XCTUnwrap(SunshineProcessSweeper.executablePath(of: pid))
        XCTAssertEqual(
            SunshineProcessSweeper.terminate(pid: pid, expectedPath: path, graceSeconds: 0.5),
            .escalated)
        process.waitUntilExit()
    }

    func testTerminateVanishedWhenProcessAlreadyGone() throws {
        let process = try spawn("/bin/sleep", ["5"])
        let pid = process.processIdentifier
        kill(pid, SIGKILL)
        process.waitUntilExit()
        XCTAssertEqual(
            SunshineProcessSweeper.terminate(pid: pid, expectedPath: externalPath, graceSeconds: 0.2),
            .vanished)
    }

    func testTerminateIdentityChangedOnPathMismatch() throws {
        let process = try spawnSigtermIgnoringProcess()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        let pid = process.processIdentifier
        XCTAssertEqual(
            SunshineProcessSweeper.terminate(pid: pid, expectedPath: externalPath, graceSeconds: 0.2),
            .identityChanged)
        // 确认未发送强制信号后进程仍存活，再手动清理
        XCTAssertTrue(process.isRunning)
        kill(pid, SIGKILL)
        process.waitUntilExit()
    }

    // MARK: - 受管 pid 暴露

    func testIdleManagerHasNoRunningPID() {
        let manager = ChildProcessSunshineManager(
            binPath: "/nonexistent/sunshine",
            confPath: "/nonexistent/sunshine.conf",
            logURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("sweeper-\(UUID().uuidString).log"))
        XCTAssertNil(manager.runningPID)
    }

    func testRegistryWithNoManagersHasNoRunningPIDs() {
        let registry = SunshineInstanceRegistry(sourceBinaryPath: "/nonexistent/sunshine")
        XCTAssertTrue(registry.runningPIDs().isEmpty)
    }
}
