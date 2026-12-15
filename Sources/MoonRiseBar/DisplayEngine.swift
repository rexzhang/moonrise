// DisplayEngine.swift — 后台引擎：建屏、实例、配置与收敛的单一隔离域。
// AppController 只做 AppKit 入口与 UI 推送；引擎状态不在主线程读写。

import CoreGraphics
import Foundation
import MoonRiseCore

/// 引擎状态快照（跨隔离值）。
struct EngineSnapshot: Sendable {
    enum Phase: Sendable, Equatable {
        case starting
        case locked
        case running
        case degraded(String)
    }

    struct InstanceState: Sendable {
        let running: Bool
        let statusLine: String
    }

    let phase: Phase
    let config: AppConfig
    let realized: [UUID: RealizedDisplay]
    let syncStatus: [UUID: String]
    let instanceStates: [UUID: InstanceState]
    let streaming: [UUID: Bool]
    let activeDisplayIDs: [CGDirectDisplayID]
}

/// 引擎命令错误（可跨隔离传递）。
struct EngineError: Error, Sendable {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}

/// 引擎 actor：全部阻塞操作（建屏、进程启停、文件复制）在此执行，主线程只等待结果。
actor DisplayEngine {
    /// 启动时读取的偏好（主线程启动同步注入，不等引擎建栈）。
    nonisolated let initialCloseSettingsOnCommandQ: Bool
    private let store: ConfigStore
    private var controller: VirtualDisplayController?
    private var registry: SunshineInstanceRegistry?
    private var orchestrator: DisplayOrchestrator?
    private var phase: EngineSnapshot.Phase = .starting
    private var streamingObserver: (@Sendable (UUID, Bool) -> Void)?
    private var hostScalingRestorePending = false

    init() {
        let store = ConfigStore()
        self.store = store
        self.initialCloseSettingsOnCommandQ = store.config.closeSettingsOnCommandQ
    }

    /// 串流状态变化观察者：由主 actor 注册，只做刷新，不参与引擎状态。
    func setStreamingObserver(_ observer: @escaping @Sendable (UUID, Bool) -> Void) {
        streamingObserver = observer
    }

    // MARK: - 生命周期

    /// 建栈并收敛；锁定态与建栈失败都通过 phase 表达，不向上抛。
    func start() {
        shutdown()
        guard ManagedSunshineStore.isReady() else {
            Log.info("Sunshine 未获取：引擎保持锁定态")
            phase = .locked
            return
        }
        do {
            let controller = try VirtualDisplayController()
            let registry = SunshineInstanceRegistry(
                sourceBinaryPath: Paths.managedSunshineExecutableURL.path)
            let store = self.store
            let orchestrator = DisplayOrchestrator(
                controller: controller,
                registry: registry,
                configProvider: { store.config },
                liveDisplayIDs: { Self.liveDisplayIDs() })
            orchestrator.streamMonitor.onStreamingChanged = { [weak self] slotID, streaming in
                Task { await self?.forwardStreaming(slotID, streaming) }
            }
            orchestrator.streamMonitor.start()
            self.controller = controller
            self.registry = registry
            self.orchestrator = orchestrator

            if store.config.keepHostScaling {
                HostDisplayModeKeeper.snapshot()
            }
            orchestrator.reconcile()
            if store.config.keepHostScaling {
                HostDisplayModeKeeper.restoreAll()
            }
            cleanupOrphanInstanceDirectories()
            phase = .running
        } catch {
            Log.error("启动失败：\(error.localizedDescription)")
            controller = nil
            registry = nil
            orchestrator = nil
            phase = .degraded(error.localizedDescription)
        }
    }

    /// 停止编排栈与全部实例；幂等，关闭后 phase 回到锁定态。
    func shutdown() {
        orchestrator?.shutdown()
        registry?.allManagers().forEach { try? $0.stop() }
        orchestrator = nil
        registry = nil
        controller = nil
        hostScalingRestorePending = false
        phase = .locked
    }

    // MARK: - 快照与落盘

    func snapshot() -> EngineSnapshot {
        let config = store.config
        var instanceStates: [UUID: EngineSnapshot.InstanceState] = [:]
        var streaming: [UUID: Bool] = [:]
        for display in config.displays {
            if display.sunshinePort == nil {
                instanceStates[display.id] = .init(running: false, statusLine: "未分配端口")
            } else if let manager = registry?.managerIfExists(for: display.id) {
                instanceStates[display.id] = .init(
                    running: manager.isActive,
                    statusLine: manager.statusLine())
            } else {
                instanceStates[display.id] = .init(running: false, statusLine: "未创建")
            }
            streaming[display.id] = orchestrator?.streamMonitor.isStreaming(slotID: display.id) ?? false
        }
        return EngineSnapshot(
            phase: phase,
            config: config,
            realized: orchestrator?.realized ?? [:],
            syncStatus: orchestrator?.syncStatus ?? [:],
            instanceStates: instanceStates,
            streaming: streaming,
            activeDisplayIDs: Self.liveDisplayIDs())
    }

    /// 运行态落盘：与引擎状态变更同域串行，避免多次异步写竞争。
    func persistState(_ snapshot: EngineSnapshot) {
        let screens = snapshot.config.displays
            .sorted { $0.slotNumber < $1.slotNumber }
            .map { display -> ScreenRuntimeState in
                let displayID = snapshot.realized[display.id]?.displayID
                let isStreaming = display.enabled
                    && displayID != nil
                    && (snapshot.streaming[display.id] ?? false)
                return ScreenRuntimeState(
                    slotID: display.id,
                    name: display.name,
                    slotNumber: display.slotNumber,
                    displayID: displayID,
                    width: display.spec.width,
                    height: display.spec.height,
                    refreshRate: display.spec.refreshRate,
                    hiDPI: display.spec.hiDPI,
                    enabled: display.enabled,
                    streaming: isStreaming,
                    sunshinePort: display.sunshinePort,
                    syncStatus: snapshot.syncStatus[display.id] ?? "")
            }
        if case .degraded(let message) = snapshot.phase {
            AppState(screens: screens, lastError: message).write()
        } else {
            AppState(screens: screens).write()
        }
    }

    // MARK: - 屏幕命令

    /// 菜单整行切换：读取当前配置 → 翻转 → 应用（在引擎内完成，避免主 actor 快照过期）。
    func toggle(slotID: UUID) throws(EngineError) {
        guard let display = store.config.displays.first(where: { $0.id == slotID }) else {
            throw EngineError("屏幕不存在")
        }
        var updated = display
        updated.enabled.toggle()
        try setEnabled(updated)
    }

    func setEnabled(_ display: DisplayConfig) throws(EngineError) {
        guard let orchestrator else { throw EngineError("Sunshine 未获取") }
        do {
            try ScreenChangeValidator.validate(display, others: store.config.displays)
        } catch {
            throw EngineError(error.localizedDescription)
        }
        guard store.config.displays.contains(where: { $0.id == display.id }) else { return }
        store.mutate { config in
            guard let idx = config.displays.firstIndex(where: { $0.id == display.id }) else { return }
            config.displays[idx] = display
        }
        do {
            try orchestrator.setEnabled(display)
        } catch {
            throw EngineError(error.localizedDescription)
        }
    }

    func delete(_ display: DisplayConfig) throws(EngineError) {
        guard store.config.displays.count > 1 else {
            throw EngineError("至少保留一块屏幕：全部停用即可，最后一块不可删除")
        }
        guard let orchestrator else { throw EngineError("Sunshine 未获取") }
        do {
            try orchestrator.remove(slotID: display.id)
        } catch {
            throw EngineError(error.localizedDescription)
        }
        store.mutate { config in
            config.displays.removeAll { $0.id == display.id }
        }
        try? FileManager.default.removeItem(at: InstanceConf.directory(for: display.id))
    }

    func applyEdit(_ newDisplay: DisplayConfig) throws(EngineError) {
        guard let orchestrator else { throw EngineError("Sunshine 未获取") }
        do {
            try ScreenChangeValidator.validate(newDisplay, others: store.config.displays)
        } catch {
            throw EngineError(error.localizedDescription)
        }
        var before: DisplayConfig?
        store.mutate { config in
            guard let idx = config.displays.firstIndex(where: { $0.id == newDisplay.id }) else { return }
            before = config.displays[idx]
            config.displays[idx] = newDisplay
        }
        guard let before else { throw EngineError("屏幕不存在") }
        do {
            if before.enabled != newDisplay.enabled {
                try orchestrator.setEnabled(newDisplay)
            } else if newDisplay.enabled {
                try orchestrator.rebuild(newDisplay)
            }
        } catch {
            throw EngineError(error.localizedDescription)
        }
    }

    func addScreen(_ candidate: DisplayConfig) throws(EngineError) {
        guard let orchestrator else { throw EngineError("Sunshine 未获取") }
        Log.info("添加屏幕：开始应用（\(candidate.width)×\(candidate.height)）")
        do {
            try ScreenChangeValidator.validate(candidate, others: store.config.displays)
        } catch {
            throw EngineError(error.localizedDescription)
        }
        var display = candidate
        display.slotNumber = (store.config.displays.map(\.slotNumber).max() ?? 0) + 1
        guard let port = allocateInstancePort() else {
            throw EngineError("可用端口段已用尽，无法新增屏幕")
        }
        display.sunshinePort = port
        store.mutate { config in
            config.displays.append(display)
        }
        do {
            try orchestrator.create(display)
        } catch {
            throw EngineError(error.localizedDescription)
        }
        Log.info("新增屏幕：\(display.name) \(display.width)x\(display.height) 端口 \(port)")
    }

    // MARK: - 实例与配置

    func restart(slotID: UUID) {
        guard let manager = registry?.managerIfExists(for: slotID) else { return }
        try? manager.restart()
    }

    func restartAll() {
        registry?.allManagers().forEach { try? $0.restart() }
    }

    /// 运行中受管实例的 pid（扫描遗留进程时用于排除）。
    func runningInstancePIDs() -> Set<Int32> {
        registry?.runningPIDs() ?? []
    }

    func setKeepHostScaling(_ enabled: Bool) {
        store.mutate { $0.keepHostScaling = enabled }
    }

    func setCloseSettingsOnCommandQ(_ enabled: Bool) {
        store.mutate { $0.closeSettingsOnCommandQ = enabled }
    }

    func setAudioStreamingDisabled(_ disabled: Bool) {
        guard store.config.sunshine.disableAudioStreaming != disabled else { return }
        store.mutate { $0.sunshine.disableAudioStreaming = disabled }
        reconcile()
    }

    // MARK: - 收敛与看门狗

    func reconcile() {
        guard let orchestrator else { return }
        orchestrator.reconcile()
        phase = .running
    }

    func watchdogTick() {
        guard let orchestrator else { return }
        orchestrator.reconcile()
        phase = .running
        for display in store.config.displays where display.enabled && display.sunshinePort != nil {
            if let manager = registry?.managerIfExists(for: display.id),
               manager.statusLine() == "未运行" {
                Log.info("看门狗：实例 \(display.name) 未运行，重新拉起")
                try? manager.start()
            }
        }
        orchestrator.streamMonitor.pollNow()
    }

    /// 拓扑变化后的 host 缩放恢复（去抖合并；keepHostScaling 门控）。
    func topologyChanged() {
        guard store.config.keepHostScaling, !hostScalingRestorePending else { return }
        hostScalingRestorePending = true
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            self.performHostScalingRestore()
        }
    }

    // MARK: - 私有

    private func forwardStreaming(_ slotID: UUID, _ streaming: Bool) {
        streamingObserver?(slotID, streaming)
    }

    private func performHostScalingRestore() {
        guard hostScalingRestorePending else { return }
        hostScalingRestorePending = false
        HostDisplayModeKeeper.restoreAll()
    }

    private func allocateInstancePort() -> Int? {
        InstanceConf.allocatePort(excluding: Set(store.config.displays.compactMap(\.sunshinePort)))
    }

    private func cleanupOrphanInstanceDirectories() {
        let root = Paths.sunshineInstancesDirectory
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        let active = Set(store.config.displays.map { $0.id.uuidString })
        for entry in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        where entry.hasSuffix(".uuid") || UUID(uuidString: entry) != nil {
            if !active.contains(entry) {
                try? FileManager.default.removeItem(at: root.appendingPathComponent(entry))
                Log.info("清理孤儿实例目录：\(entry)")
            }
        }
    }

    nonisolated static func liveDisplayIDs() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 64)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }
}
