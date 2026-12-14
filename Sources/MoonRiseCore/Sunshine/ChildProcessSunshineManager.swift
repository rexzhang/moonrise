import Foundation

/// spawn 失败（类型化：编排层按类型给逐槽状态）。
public enum SunshineSpawnError: LocalizedError {
    /// 端口族被其他进程占用（不终止占用者、不自动换号；释放后用户点重启重试）。
    case portBusy(base: Int)

    public var errorDescription: String? {
        switch self {
        case .portBusy(let base):
            return "端口 \(base) 族被其他进程占用（释放后点「重启串流」重试）"
        }
    }
}

/// 退避重启计算器：5s 起倍增，封顶 60s；运行稳定后可重置。
public struct RestartBackoff {
    public private(set) var attempt = 0
    public let base: TimeInterval
    public let cap: TimeInterval

    public init(base: TimeInterval = 5, cap: TimeInterval = 60) {
        self.base = base
        self.cap = cap
    }

    public mutating func nextDelay() -> TimeInterval {
        let delay = min(base * pow(2, Double(attempt)), cap)
        attempt += 1
        return delay
    }

    public mutating func reset() {
        attempt = 0
    }
}

/// 以子进程方式管理一个 Sunshine 实例（MoonRise 为父进程）：
/// 退出连带停止，异常退出退避重启；逐槽独立 conf/二进制副本/日志/HOME。
///
/// 边界（2026-12 实例隔离改造）：本类只操作自己 spawn 的 Process；
/// 归属不明的进程一律不发信号——MoonRise 不再扫描、清杀外部 Sunshine。
///
/// TCC 归属：子进程的屏幕捕获/辅助功能按"责任进程"归属 MoonRise.app，
/// 由 scripts/make-cert.sh 生成的自签代码签名证书（MoonRiseSelfSign）保证
/// 跨重建稳定——ad-hoc 签名每次重建 cdhash 变化会导致授权失效。
public final class ChildProcessSunshineManager: SunshineManaging, @unchecked Sendable {
    // 线程安全：可变状态全部收口在串行 queue 内（跨队列读走 queue.sync），故可标记 Sendable。

    public enum RunState: Equatable {
        case idle
        case running(pid: Int32)
        case crashed(retries: Int)
        /// 端口族被占用等可重试失败（不进退避，用户释放端口后手动重启）。
        case failed(String)
    }

    /// 实例名（日志与诊断区分用；= 屏幕显示名）
    public let label: String

    private let queue = DispatchQueue(label: "com.moonrise.sunshine-child")
    private let binPath: String
    private let confPath: String
    private let logURL: URL
    /// 子进程 HOME（nil = 继承宿主环境；生产路径 = 槽内 home/）。
    private let homeDirectory: URL?
    /// 子进程工作目录（nil = 继承宿主当前目录）。
    private let workingDirectory: URL?
    /// base 端口（非 nil 时每次实际 spawn 前做端口族预检）。
    private let basePort: Int?

    private var process: Process?
    private var startedAt: Date?
    private var isStopping = false
    private var backoff = RestartBackoff()
    private var runState: RunState = .idle
    /// 退避重启代际：stop() 递增使已排队的延迟重启失效。
    private var restartGeneration = 0

    public init(
        binPath: String,
        confPath: String,
        logURL: URL,
        label: String = "Sunshine",
        homeDirectory: URL? = nil,
        workingDirectory: URL? = nil,
        basePort: Int? = nil
    ) {
        self.binPath = binPath
        self.confPath = confPath
        self.logURL = logURL
        self.label = label
        self.homeDirectory = homeDirectory
        self.workingDirectory = workingDirectory
        self.basePort = basePort
        try? Paths.ensureParentDirectory(of: logURL)
    }

    // MARK: - SunshineManaging

    public func detect() -> SunshineInstallInfo? {
        FileManager.default.isExecutableFile(atPath: binPath) ? SunshineInstallInfo(binaryPath: binPath) : nil
    }

    public func start() throws {
        try queue.sync { try startLocked() }
    }

    public func stop() throws {
        // 摘引用在队列内；SIGTERM 与轮询在队列外（避免阻塞 statusLine 等调用）
        let victim: Process? = queue.sync { () -> Process? in
            restartGeneration += 1   // 使已排队的退避重启失效
            guard let p = process, p.isRunning else {
                process = nil
                runState = .idle
                backoff.reset()
                return nil
            }
            isStopping = true
            return p
        }
        guard let victim else { return }
        victim.interrupt()  // SIGTERM
        let deadline = Date().addingTimeInterval(5)
        while victim.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if victim.isRunning {
            kill(victim.processIdentifier, SIGKILL)
        }
        queue.sync {
            process = nil
            runState = .idle
            backoff.reset()
        }
    }

    public func restart() throws {
        try stop()
        try start()
    }

    /// 进程活跃（运行中或退避重启排队中）；failed = 不活跃（用户可重试）。
    public var isActive: Bool {
        queue.sync {
            switch runState {
            case .running, .crashed: return true
            case .idle, .failed: return false
            }
        }
    }

    public func statusLine() -> String {
        queue.sync {
            switch runState {
            case .idle:
                return "未运行"
            case .running(let pid):
                return "运行中 pid=\(pid)"
            case .crashed(let retries):
                return "退避重启中（第 \(retries) 次失败）"
            case .failed(let message):
                return message
            }
        }
    }

    public var runningPID: Int32? {
        queue.sync {
            if case .running(let pid) = runState { return pid }
            return nil
        }
    }

    // MARK: - 内部

    private func startLocked() throws {
        if case .running = runState { return }  // 幂等
        // 端口族预检：每次实际 spawn 都做（异常退出后的自动重启同样过检）。
        if let basePort, !InstanceConf.isFamilyBindable(basePort) {
            let message = "端口 \(basePort) 族被其他进程占用"
            runState = .failed(message)
            throw SunshineSpawnError.portBusy(base: basePort)
        }
        try spawnLocked()
    }

    private func spawnLocked() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binPath)
        p.arguments = [confPath]
        // 槽内 HOME：Sunshine 按 HOME 派生 appdata（apps.json/封面落槽内）；
        // 仅覆盖 HOME，其余继承宿主环境（PATH 等供 Sunshine 启动应用命令使用）。
        if let homeDirectory {
            var environment = ProcessInfo.processInfo.environment
            environment["HOME"] = homeDirectory.path
            p.environment = environment
        }
        if let workingDirectory {
            p.currentDirectoryURL = workingDirectory
        }
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        if let handle = try? FileHandle(forWritingTo: logURL) {
            _ = try? handle.seekToEnd()
            p.standardOutput = handle
            p.standardError = handle
        }

        let spawnTime = Date()
        p.terminationHandler = { [weak self] terminated in
            self?.handleTermination(process: terminated, spawnTime: spawnTime)
        }
        try p.run()

        process = p
        startedAt = spawnTime
        isStopping = false
        runState = .running(pid: p.processIdentifier)
        Log.info("[\(label)] Sunshine 子进程已启动 pid=\(p.processIdentifier)")
    }

    private func handleTermination(process terminated: Process, spawnTime: Date) {
        queue.async { [weak self] in
            guard let self, self.process === terminated else { return }
            self.process = nil

            if self.isStopping {
                self.isStopping = false
                self.runState = .idle
                self.backoff.reset()
                Log.info("[\(self.label)] Sunshine 已停止")
                return
            }

            // 异常退出：稳定运行超过 120s 视为偶发，重置退避
            if Date().timeIntervalSince(spawnTime) > 120 {
                self.backoff.reset()
            }

            let retries = self.backoff.attempt
            let delay = self.backoff.nextDelay()
            self.runState = .crashed(retries: retries)
            Log.info("[\(self.label)] Sunshine 异常退出（code=\(terminated.terminationStatus)），\(Int(delay))s 后重启")
            let generation = self.restartGeneration
            self.queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                guard self.restartGeneration == generation,
                      self.process == nil, !self.isStopping else { return }
                if case .crashed = self.runState {
                    _ = try? self.spawnLocked()
                }
            }
        }
    }
}
