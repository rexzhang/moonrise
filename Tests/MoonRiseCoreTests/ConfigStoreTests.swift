import XCTest
@testable import MoonRiseCore

final class ConfigStoreTests: XCTestCase {
    /// 迁移测试用确定性分配器：从 48555 起步进 7 顺发（与生产分配器无关，仅验证调用契约）。
    private static func makeSequentialAllocator(start: Int = 48_555, step: Int = 7) -> (Set<Int>) -> Int? {
        var next = start
        return { taken in
            while taken.contains(next) { next += step }
            defer { next += step }
            return next
        }
    }

    private func freshDefaults() -> UserDefaults {
        let suiteName = "test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock {
            // 在 teardown 闭包内重建实例，避免把非 Sendable 的 UserDefaults 送进隔离闭包
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    func testMutatePersistsAcrossInstances() {
        let defaults = freshDefaults()
        let store = ConfigStore(defaults: defaults)
        store.mutate { $0.keepHostScaling = false }
        store.mutate { $0.sunshine.disableAudioStreaming = false }

        let reopened = ConfigStore(defaults: defaults)
        XCTAssertFalse(reopened.config.keepHostScaling)
        XCTAssertFalse(reopened.config.sunshine.disableAudioStreaming)
    }

    func testAudioMutation() {
        let defaults = freshDefaults()
        let store = ConfigStore(defaults: defaults)
        store.mutate { $0.sunshine.disableAudioStreaming = false }
        XCTAssertFalse(store.config.sunshine.disableAudioStreaming)
    }

    func testCloseSettingsOnCommandQMutationPersists() {
        let defaults = freshDefaults()
        let store = ConfigStore(defaults: defaults)
        XCTAssertTrue(store.config.closeSettingsOnCommandQ)
        store.mutate { $0.closeSettingsOnCommandQ = false }
        XCTAssertFalse(store.config.closeSettingsOnCommandQ)

        let reopened = ConfigStore(defaults: defaults)
        XCTAssertFalse(reopened.config.closeSettingsOnCommandQ)
    }

    func testLegacyFileImportArchivesAndPopulatesBlob() throws {
        let defaults = freshDefaults()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let legacy = dir.appendingPathComponent("config.json")
        var sample = AppConfig()
        sample.sunshine.disableAudioStreaming = false
        try JSONEncoder().encode(sample).write(to: legacy)

        let store = ConfigStore(
            defaults: defaults, legacyURL: legacy,
            allocatePort: Self.makeSequentialAllocator())
        XCTAssertFalse(store.config.sunshine.disableAudioStreaming)
        // 种子槽迁移后必须有端口（否则实例链路不可用）
        XCTAssertNotNil(store.config.displays.first?.sunshinePort)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path), "旧文件已改名归档")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.json.imported").path))
        // blob 已落库：再次打开不依赖旧文件，端口冻结不漂移
        let reopened = ConfigStore(
            defaults: defaults, legacyURL: legacy,
            allocatePort: { _ in XCTFail("重开不应再分配端口"); return nil })
        XCTAssertEqual(reopened.config.sunshine.disableAudioStreaming, false)
        XCTAssertEqual(reopened.config.displays.first?.sunshinePort, store.config.displays.first?.sunshinePort)
    }

    func testCorruptBlobKeepsSourceAndUsesInMemoryDefaults() {
        let defaults = freshDefaults()
        let corrupt = "不是 JSON".data(using: .utf8)!
        defaults.set(corrupt, forKey: "appConfig")
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("config.json")
        let store = ConfigStore(
            defaults: defaults, legacyURL: missing,
            allocatePort: { _ in XCTFail("损坏配置不得迁移分配"); return nil })
        XCTAssertEqual(store.config, .standard)
        // 源数据原样保留（不覆盖、不迁移）
        XCTAssertEqual(defaults.data(forKey: "appConfig"), corrupt)
    }

    func testCorruptLegacyFileKeepsSourceWithoutImport() throws {
        let defaults = freshDefaults()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let legacy = dir.appendingPathComponent("config.json")
        try "broken".write(to: legacy, atomically: true, encoding: .utf8)

        let store = ConfigStore(
            defaults: defaults, legacyURL: legacy,
            allocatePort: { _ in XCTFail("损坏旧文件不得迁移分配"); return nil })
        XCTAssertEqual(store.config, .standard)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path), "损坏旧文件保留原样")
        XCTAssertNil(defaults.data(forKey: "appConfig"), "不写入 blob")
    }

    /// 迁移只给无端口槽分配；已冻结端口（含停用槽）与身份字段原样保留。
    func testMigrationAssignsOnlyUnassignedSlotsAndPreservesIdentity() {
        let defaults = freshDefaults()
        let renamedDisabled = DisplayConfig(
            slotNumber: 1, name: " renamed screen ", width: 1920, height: 1080,
            refreshRate: 60, hiDPI: false, enabled: false, sunshinePort: 48_089)
        let unassigned = DisplayConfig(
            slotNumber: 2, name: "Moon 2", width: 2560, height: 1600, refreshRate: 60)
        let original = AppConfig(displays: [renamedDisabled, unassigned])
        let blob = try! JSONEncoder().encode(original)
        defaults.set(blob, forKey: "appConfig")

        let store = ConfigStore(
            defaults: defaults,
            allocatePort: Self.makeSequentialAllocator(start: 49_000, step: 100))
        XCTAssertEqual(store.config.displays[0].sunshinePort, 48_089, "已冻结端口不重分配")
        XCTAssertFalse(store.config.displays[0].enabled)
        XCTAssertEqual(store.config.displays[0].name, " renamed screen ")
        XCTAssertEqual(store.config.displays[0].id, renamedDisabled.id)
        XCTAssertNotNil(store.config.displays[1].sunshinePort)
        XCTAssertEqual(store.config.displays[1].id, unassigned.id)

        // 分配结果已持久化：重开不漂移
        let reopened = ConfigStore(
            defaults: defaults,
            allocatePort: { _ in XCTFail("重开不应再分配端口"); return nil })
        XCTAssertEqual(reopened.config, store.config)
    }

    /// 端口耗尽：拿不到端口的槽保持 nil，不阻断其他槽；其余端口原样保留。
    func testMigrationPortExhaustedKeepsSlotsNil() {
        let defaults = freshDefaults()
        let first = DisplayConfig(slotNumber: 1, name: "Moon 1", width: 2560, height: 1600, refreshRate: 60)
        let second = DisplayConfig(slotNumber: 2, name: "Moon 2", width: 1920, height: 1080, refreshRate: 60)
        defaults.set(try! JSONEncoder().encode(AppConfig(displays: [first, second])), forKey: "appConfig")

        let store = ConfigStore(defaults: defaults, allocatePort: { _ in nil })
        XCTAssertNil(store.config.displays[0].sunshinePort)
        XCTAssertNil(store.config.displays[1].sunshinePort)
        XCTAssertEqual(store.config.displays.count, 2, "端口耗尽不丢槽位")
    }
}
