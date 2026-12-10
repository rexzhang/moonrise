import XCTest
@testable import MoonRiseCore

final class ManagedSunshineStoreTests: XCTestCase {
    // 测试内共用的版本字面量与资产地址
    private let belowMinimumTag = "v2026.914.233613"
    private let minimumTag = ManagedSunshineStore.minimumSupportedVersion
    private let supportedTag = "v2026.1112.40957"
    private let newerTag = "v2027.1.3"
    private let bundledTag = "v2026.1112.10000"
    private let digitOnlyTag = "v2026.1100"
    /// Info.plist 版本号（不带 v 前缀）。
    private let versionNumber = "2026.1210.14002"
    private var assetURL: URL { URL(string: "https://example.com/Sunshine-macOS-\(ManagedSunshineStore.archAssetName).dmg")! }

    private func release(tag: String, hasAsset: Bool = false) -> ManagedSunshineStore.Release {
        ManagedSunshineStore.Release(
            tag: tag, publishedAt: "", isPrerelease: false,
            downloadURL: hasAsset ? assetURL : nil, size: nil)
    }

    // MARK: - 版本比较（tag 语义：数字分段，缺段补 0）

    func testIsVersionComparisons() {
        XCTAssertTrue(ManagedSunshineStore.isVersion(minimumTag, atLeast: minimumTag))
        XCTAssertTrue(ManagedSunshineStore.isVersion(supportedTag, atLeast: minimumTag), "缺段补 0")
        XCTAssertFalse(ManagedSunshineStore.isVersion(belowMinimumTag, atLeast: minimumTag))
        XCTAssertTrue(ManagedSunshineStore.isVersion(newerTag, atLeast: minimumTag))
        XCTAssertFalse(ManagedSunshineStore.isVersion(digitOnlyTag, atLeast: minimumTag), "数字比较而非逐位")
    }

    func testMinimumSupportedReleaseFlag() {
        XCTAssertFalse(release(tag: belowMinimumTag).isSupported)
        XCTAssertTrue(release(tag: supportedTag).isSupported)
    }

    // MARK: - 可用版本列表过滤

    func testInstallableReleasesDropsUnsupportedAndMissingAsset() {
        let releases = [
            release(tag: newerTag, hasAsset: true),
            release(tag: supportedTag, hasAsset: false),
            release(tag: belowMinimumTag, hasAsset: true)
        ]
        let installable = ManagedSunshineStore.installableReleases(in: releases)
        XCTAssertEqual(installable.map(\.tag), [newerTag], "只保留达到最低版本且有本机架构资产的条目")
    }

    // MARK: - 检查更新结论

    func testUpdateStatusNotInstalled() {
        let status = ManagedSunshineStore.updateStatus(
            installedTag: nil, releases: [release(tag: supportedTag, hasAsset: true)])
        XCTAssertEqual(status, .notInstalled(latestTag: supportedTag))
    }

    func testUpdateStatusUpdateAvailable() {
        let status = ManagedSunshineStore.updateStatus(
            installedTag: belowMinimumTag, releases: [release(tag: supportedTag, hasAsset: true)])
        XCTAssertEqual(status, .updateAvailable(installedTag: belowMinimumTag, latestTag: supportedTag))
    }

    func testUpdateStatusUpToDate() {
        let status = ManagedSunshineStore.updateStatus(
            installedTag: supportedTag, releases: [release(tag: supportedTag, hasAsset: true)])
        XCTAssertEqual(status, .upToDate(installedTag: supportedTag, latestTag: supportedTag))
    }

    func testUpdateStatusInstalledAhead() {
        let status = ManagedSunshineStore.updateStatus(
            installedTag: newerTag, releases: [release(tag: supportedTag, hasAsset: true)])
        XCTAssertEqual(status, .installedAhead(installedTag: newerTag, latestTag: supportedTag))
    }

    func testUpdateStatusInstalledTagNotInList() {
        let newerAvailable = ManagedSunshineStore.updateStatus(
            installedTag: bundledTag, releases: [release(tag: supportedTag, hasAsset: true)])
        XCTAssertEqual(newerAvailable, .updateAvailable(installedTag: bundledTag, latestTag: supportedTag),
                       "已装版本不在列表内且低于列表首项 → 有更新")
        let ahead = ManagedSunshineStore.updateStatus(
            installedTag: newerTag, releases: [release(tag: supportedTag, hasAsset: true)])
        XCTAssertEqual(ahead, .installedAhead(installedTag: newerTag, latestTag: supportedTag),
                       "已装版本不在列表内且高于列表首项 → 晚于最新发布")
    }

    func testUpdateStatusEmptyReleasesIsNil() {
        XCTAssertNil(ManagedSunshineStore.updateStatus(installedTag: supportedTag, releases: []))
        XCTAssertNil(ManagedSunshineStore.updateStatus(installedTag: nil, releases: []))
    }

    func testNonNumericSegmentsDropped() {
        // 已知边界：含非数字的分段被整段丢弃，"v2026.1112-beta" 按 "v2026" 参与比较
        XCTAssertFalse(ManagedSunshineStore.isVersion("v2026.1112-beta", atLeast: minimumTag))
        XCTAssertTrue(ManagedSunshineStore.isVersion(minimumTag, atLeast: "v2026.1112-beta"))
    }

    // MARK: - 主按钮标题

    func testActionTitleByStatus() {
        XCTAssertEqual(ManagedSunshineStore.actionTitle(
            status: .notInstalled(latestTag: supportedTag), isInstalled: false, isAcquiring: false), "安装")
        XCTAssertEqual(ManagedSunshineStore.actionTitle(
            status: .updateAvailable(installedTag: minimumTag, latestTag: supportedTag),
            isInstalled: true, isAcquiring: false), "更新")
        XCTAssertEqual(ManagedSunshineStore.actionTitle(
            status: .upToDate(installedTag: supportedTag, latestTag: supportedTag),
            isInstalled: true, isAcquiring: false), "强制更新")
        XCTAssertEqual(ManagedSunshineStore.actionTitle(
            status: .installedAhead(installedTag: newerTag, latestTag: supportedTag),
            isInstalled: true, isAcquiring: false), "强制更新")
    }

    func testActionTitlePlaceholderWithoutStatus() {
        XCTAssertEqual(ManagedSunshineStore.actionTitle(
            status: nil, isInstalled: false, isAcquiring: false), "安装")
        XCTAssertEqual(ManagedSunshineStore.actionTitle(
            status: nil, isInstalled: true, isAcquiring: false), "更新")
    }

    func testActionTitleAcquiringTakesPrecedence() {
        XCTAssertEqual(ManagedSunshineStore.actionTitle(
            status: .upToDate(installedTag: supportedTag, latestTag: supportedTag),
            isInstalled: true, isAcquiring: true), "查看进度")
        XCTAssertEqual(ManagedSunshineStore.actionTitle(
            status: nil, isInstalled: false, isAcquiring: true), "查看进度")
    }

    func testActionTitleNotInstalledOverridesStaleStatus() {
        // 换装失败且未回滚：状态仍是旧的「已是最新」，受管副本已缺失
        XCTAssertEqual(ManagedSunshineStore.actionTitle(
            status: .upToDate(installedTag: supportedTag, latestTag: supportedTag),
            isInstalled: false, isAcquiring: false), "安装")
    }

    func testActionTitleContradictoryStatusFallsBack() {
        XCTAssertEqual(ManagedSunshineStore.actionTitle(
            status: .notInstalled(latestTag: supportedTag), isInstalled: true, isAcquiring: false), "更新")
    }

    // MARK: - 已装版本读取（直接解析 Info.plist，避开 NSBundle 缓存）

    func testBundleVersionReadsInfoPlistDirectly() throws {
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("Sunshine-\(UUID().uuidString).app")
        let contents = bundle.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let plist: [String: Any] = ["CFBundleShortVersionString": versionNumber]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        XCTAssertEqual(ManagedSunshineStore.bundleVersion(at: bundle), versionNumber)
    }

    func testBundleVersionNilWhenPlistMissing() {
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("Sunshine-\(UUID().uuidString).app")
        XCTAssertNil(ManagedSunshineStore.bundleVersion(at: bundle))
    }

    // MARK: - 就绪判定（唯一来源 = 受管副本）

    func testIsReadyFalseWhenManagedBinaryMissing() {
        // 测试环境不落受管副本：以路径注入不可行（isReady 读固定路径），
        // 此处断言当前机器语义——受管目录存在与否决定返回值，且与可执行文件一致
        let expected = FileManager.default.isExecutableFile(atPath: Paths.managedSunshineExecutableURL.path)
        XCTAssertEqual(ManagedSunshineStore.isReady(), expected)
    }

    func testArchAssetNameIsKnown() {
        XCTAssertTrue(["arm64", "x86_64"].contains(ManagedSunshineStore.archAssetName))
    }
}
