import Foundation

/// 重置用户默认 Sunshine 的屏幕选择：仅移除默认 conf 中生效的 output_name 行，
/// 让 Sunshine 恢复自行选择默认屏幕。MoonRise 对用户默认 Sunshine 的唯一写入点，
/// 须经用户在设置窗口显式确认触发；不触碰其他键、凭据、配对，也不发重启信号。
public enum DefaultSunshineReset {
    public enum Outcome: Equatable {
        case changed          // 已移除 output_name 并写盘
        case unchanged        // 文件不存在或无生效键——无需更改
    }

    enum ResetError: LocalizedError {
        case notRegularFile(String)
        case readFailed(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .notRegularFile(let path):
                return "\(path) 不是普通文件（可能是符号链接），已停止重置"
            case .readFailed(let path):
                return "无法读取 \(path)（权限或编码问题），已停止重置"
            case .writeFailed(let path):
                return "无法写入 \(path)（权限问题），未做任何更改"
            }
        }
    }

    /// 默认 conf 路径（~/.config/sunshine/sunshine.conf；Sunshine 的 macOS appdata 固定按 HOME 派生）。
    public static let defaultConfURL = Paths.home
        .appendingPathComponent(".config/sunshine/sunshine.conf")

    /// 读取前展示用路径（弹窗信息）。
    public static var displayPath: String { defaultConfURL.path }

    /// 执行重置：仅删除全部生效的 output_name 行。
    /// 文件缺失或无该键 → .unchanged（不创建文件）；符号链接/非普通文件/读写失败 → 抛错停止；
    /// 其余行逐字节保留，仅在有变化时原子替换（保留文件权限）。
    /// 与 Sunshine Web UI 的并发保存不互斥（调用方提示用户不要同时保存）。
    public static func perform(at target: URL = defaultConfURL) throws -> Outcome {
        let fm = FileManager.default
        let url = target
        guard fm.fileExists(atPath: url.path) else { return .unchanged }
        guard (try? fm.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeRegular else {
            throw ResetError.notRegularFile(url.path)
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw ResetError.readFailed(url.path)
        }
        let (result, newText) = ConfFile.removeValue(in: text, key: "output_name")
        guard result == .changed else { return .unchanged }
        // 原子替换会以默认权限落新文件——先取原权限，写回后恢复
        let originalPermissions = (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
        do {
            try newText.write(to: url, atomically: true, encoding: .utf8)
            if let originalPermissions {
                try? fm.setAttributes([.posixPermissions: originalPermissions], ofItemAtPath: url.path)
            }
        } catch {
            throw ResetError.writeFailed(url.path)
        }
        Log.info("已移除默认 Sunshine conf 的 output_name：\(url.path)")
        return .changed
    }
}
