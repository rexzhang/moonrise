// SunshineProcessSweeper.swift — 非受管 Sunshine 进程的枚举、分类与结束。
// 只按可执行文件 basename == "sunshine" 入围；当前受管实例与自身进程永不列出、永不发信号。
// 结束由用户逐进程确认触发（Sunshine 页），先 SIGTERM，超时复核路径一致后才升级 SIGKILL。

import Darwin
import Foundation

/// 一个可被结束的 Sunshine 进程。
public struct SunshineProcessInfo: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// 可执行路径不在 MoonRise 受管实例目录下。
        case external
        /// 可执行路径在受管实例目录下、但当前不在进程登记表中（上次运行遗留）。
        case orphanedManaged
    }

    public let pid: Int32
    public let executablePath: String
    public let kind: Kind

    /// 一次扫描内唯一，廉价可哈希的稳定身份。
    public var id: Int32 { pid }

    public init(pid: Int32, executablePath: String, kind: Kind) {
        self.pid = pid
        self.executablePath = executablePath
        self.kind = kind
    }
}

/// 结束操作的结局。
public enum TerminationOutcome: Sendable, Equatable {
    /// SIGTERM 后已退出。
    case graceful
    /// SIGKILL 后已退出。
    case escalated
    /// 发送信号前已不存在。
    case vanished
    /// 无权限发送信号。
    case accessDenied
    /// pid 已被复用（可执行路径已变化），未发送强制信号。
    case identityChanged
    /// 强制结束后仍存活。
    case stillRunning
}

public enum SunshineProcessSweeper {

    // MARK: - 枚举与分类

    /// 扫描非受管 Sunshine 进程（按 pid 升序）。
    /// `managedRoot` = 受管实例根目录；`runningManagedPIDs` = 当前登记表中运行中的实例 pid。
    public static func scan(
        managedRoot: String,
        runningManagedPIDs: Set<Int32>,
        selfPID: Int32 = getpid()
    ) -> [SunshineProcessInfo] {
        allPIDs().compactMap { pid in
            guard let path = executablePath(of: pid),
                  let kind = classify(
                    executablePath: path, pid: pid, selfPID: selfPID,
                    managedRoot: managedRoot, runningManagedPIDs: runningManagedPIDs)
            else { return nil }
            return SunshineProcessInfo(pid: pid, executablePath: path, kind: kind)
        }
        .sorted { $0.pid < $1.pid }
    }

    /// 归属分类：nil = 不列入（非 sunshine、自身、运行中的受管实例）。
    static func classify(
        executablePath: String,
        pid: Int32,
        selfPID: Int32,
        managedRoot: String,
        runningManagedPIDs: Set<Int32>
    ) -> SunshineProcessInfo.Kind? {
        guard pid != selfPID, !runningManagedPIDs.contains(pid) else { return nil }
        let path = URL(fileURLWithPath: executablePath).standardizedFileURL.path
        // 官方 .app 内的可执行文件名是 Sunshine（大写），brew 源为 sunshine
        guard (path as NSString).lastPathComponent.lowercased() == "sunshine" else { return nil }
        let root = URL(fileURLWithPath: managedRoot).standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix) ? .orphanedManaged : .external
    }

    // MARK: - 结束

    /// 先 SIGTERM，`graceSeconds` 内未退出则复核路径后升级 SIGKILL。
    public static func terminate(
        pid: Int32,
        expectedPath: String,
        graceSeconds: Double = 3
    ) -> TerminationOutcome {
        guard isAlive(pid) else { return .vanished }
        guard kill(pid, SIGTERM) == 0 else {
            return errno == ESRCH ? .vanished : .accessDenied
        }
        if waitForExit(pid, timeout: graceSeconds) { return .graceful }

        // 复核身份：扫描到确认之间 pid 可能已被复用
        guard let currentPath = executablePath(of: pid) else { return .graceful }
        guard currentPath == expectedPath else { return .identityChanged }

        guard kill(pid, SIGKILL) == 0 else {
            return errno == ESRCH ? .graceful : .accessDenied
        }
        return waitForExit(pid, timeout: 2) ? .escalated : .stillRunning
    }

    // MARK: - 系统调用薄壳

    static func allPIDs() -> [Int32] {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(capacity) + 32)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard count > 0 else { return [] }
        return Array(pids.prefix(Int(count))).filter { $0 > 0 }
    }

    static func executablePath(of pid: Int32) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE（4 × MAXPATHLEN）在 Swift 中不可用，按同一取值固定
        let bufferSize = 4096
        var buffer = [CChar](repeating: 0, count: bufferSize)
        let length = buffer.withUnsafeMutableBufferPointer { ptr in
            proc_pidpath(pid, ptr.baseAddress, UInt32(bufferSize))
        }
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func isAlive(_ pid: Int32) -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM   // 存在但无权限
    }

    /// 轮询等待进程退出；返回 true = 已退出。
    private static func waitForExit(_ pid: Int32, timeout: Double) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        let interval = 0.05
        while Date() < deadline {
            if !isAlive(pid) { return true }
            Thread.sleep(forTimeInterval: interval)
        }
        return !isAlive(pid)
    }
}
