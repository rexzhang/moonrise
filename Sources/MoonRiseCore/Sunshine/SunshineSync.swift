import Foundation

/// Sunshine 联动：把虚拟屏 displayID 写进实例 conf 的 output_name，变了才重启。
/// 每块屏（含原首屏）都走逐槽实例 conf；MoonRise 不再读写用户默认 Sunshine 配置。
public enum SunshineSync {
    public enum Outcome: Equatable {
        case synced          // conf 有变化（调用方重启该实例）
        case unchanged       // 值本来就对（调用方 start 保活）
        case failed(String)  // 其它失败（原因）
    }

    /// 扩展屏实例 conf 同步（幂等；缺失代建——实例 conf 为 MoonRise 自有文件）。
    /// 返回 .synced 表示 conf 有变化（调用方重启该实例）；.unchanged 表示一致（调用方 start 保活）。
    public static func syncInstance(display: DisplayConfig, outputName: UInt32, audioDisabled: Bool) throws -> Outcome {
        guard display.sunshinePort != nil else { return .unchanged }
        let values = InstanceConf.targetValues(for: display, outputName: outputName, audioDisabled: audioDisabled)
        let result = try ConfFile.syncValues(
            configPath: InstanceConf.confURL(for: display.id).path,
            values: values,
            createsIfMissing: true)
        return result == .changed ? .synced : .unchanged
    }
}
