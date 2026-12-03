import Foundation
import Observation

/// 应用设置统一存储：UserDefaults 单键 JSON blob，全部设置修改经 mutate 收口。
/// 首启自动导入旧 config.json（改名归档 .imported），此后 UserDefaults 为唯一持久层。
@Observable
public final class ConfigStore {
    private static let blobKey = "appConfig"

    private let defaults: UserDefaults
    /// 端口分配（含端口族探测；注入便于测试）。
    private let allocatePort: (Set<Int>) -> Int?

    /// 当前设置快照（只读；编排层与页面经此读取）。
    public private(set) var config: AppConfig

    /// 便捷构造（生产路径）：端口族探测分配器。
    public convenience init(
        defaults: UserDefaults = .standard,
        legacyURL: URL = Paths.configURL
    ) {
        self.init(
            defaults: defaults,
            legacyURL: legacyURL,
            allocatePort: { InstanceConf.allocatePort(excluding: $0) })
    }

    /// - Note: 串行入口（App 启动单线程调用）。三条来源（blob / 旧 config.json / 新装种子）
    ///   统一补齐无端口槽：先预留全部已冻结端口（含停用槽），再按槽列表顺序分配；
    ///   分配结果先写入同一 blob 再发布快照。已冻结端口与槽位身份字段一律原样保留。
    ///   已有 blob 或旧文件解码失败时保留源数据不动（不覆盖、不归档、不迁移），
    ///   本次以内存默认配置运行，等待人工处理。
    public init(
        defaults: UserDefaults = .standard,
        legacyURL: URL = Paths.configURL,
        allocatePort: @escaping (Set<Int>) -> Int?
    ) {
        self.defaults = defaults
        self.allocatePort = allocatePort

        if let data = defaults.data(forKey: Self.blobKey) {
            guard let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) else {
                Log.error("配置 blob 解析失败，保留原数据不迁移；本次使用内存默认配置")
                config = .standard
                return
            }
            config = Self.migrated(from: decoded, allocatePort: allocatePort, defaults: defaults)
            return
        }

        // 无 blob → 旧 config.json 导入（解析成功才写 blob 并归档；失败保留原文件）
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyURL.path) else {
            config = Self.migrated(from: .standard, allocatePort: allocatePort, defaults: defaults)
            return
        }
        guard let data = try? Data(contentsOf: legacyURL),
              let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            Log.error("旧配置解析失败，保留原文件不导入：\(legacyURL.path)")
            config = .standard
            return
        }
        let migratedConfig = Self.migrated(from: decoded, allocatePort: allocatePort, defaults: defaults)
        if let data = try? JSONEncoder().encode(migratedConfig) {
            defaults.set(data, forKey: Self.blobKey)
        }
        let archived = legacyURL.deletingPathExtension().appendingPathExtension("json.imported")
        try? fm.removeItem(at: archived)
        try? fm.moveItem(at: legacyURL, to: archived)
        Log.info("旧配置已导入 UserDefaults 并归档：\(archived.path)")
        config = migratedConfig
    }

    /// 给无端口槽补分配（已冻结端口全部预留，含停用槽）；身份字段原样保留。
    /// 端口耗尽的槽保持 nil（后续可重试），不阻断其他槽。无变化时原样返回；
    /// 有变化先写同一 blob 再返回（发布快照前先持久化）。
    private static func migrated(
        from decoded: AppConfig,
        allocatePort: (Set<Int>) -> Int?,
        defaults: UserDefaults
    ) -> AppConfig {
        var updated = decoded
        var taken = Set(decoded.displays.compactMap(\.sunshinePort))
        for index in updated.displays.indices where updated.displays[index].sunshinePort == nil {
            guard let port = allocatePort(taken) else { break }
            updated.displays[index].sunshinePort = port
            taken.insert(port)
        }
        guard updated != decoded else { return decoded }
        if let data = try? JSONEncoder().encode(updated) {
            defaults.set(data, forKey: Self.blobKey)
        }
        return updated
    }

    /// 唯一写通道：改 → 持久化（@Observable 自动通知观察方）。
    public func mutate(_ change: (inout AppConfig) -> Void) {
        var updated = config
        change(&updated)
        guard updated != config else { return }
        config = updated
        persist(updated)
    }

    private func persist(_ target: AppConfig) {
        guard let data = try? JSONEncoder().encode(target) else { return }
        defaults.set(data, forKey: Self.blobKey)
    }

}
