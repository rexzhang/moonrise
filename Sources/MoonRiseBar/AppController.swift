// AppController.swift — App 主体：主 actor 生命周期壳 + 引擎编排接线 + 守护。
// 菜单栏由 SwiftUI MenuBarExtra 承载（MenuBarPanelView），本类只暴露可观察状态；
// 全部管理操作收敛于设置窗口（SettingsCoordinator），阻塞操作交给 DisplayEngine。

import AppKit
import Combine
import CoreGraphics
import ServiceManagement
import MoonRiseCore

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    // MARK: - 状态

    enum Phase: Equatable {
        case starting
        case locked          // Sunshine 未获取：不建屏/不启实例，引导设置窗口 Sunshine 页
        case running
        case degraded(message: String)
    }

    /// 每屏摘要（菜单面板 / 诊断 / 管理窗口共用）
    struct ScreenSummary: Identifiable {
        var id: UUID { slotID }
        let slotID: UUID
        let name: String
        let slotNumber: Int
        let displayID: CGDirectDisplayID?
        let spec: DisplaySpec
        let enabled: Bool
        let port: Int?
        let state: ScreenState
        let syncStatus: String
        let instanceStatus: String
        let instanceRunning: Bool
    }

    private let engine = DisplayEngine()
    private let sunshineStore = ManagedSunshineStore()

    private var busy = false
    private var watchdog: Timer?
    private var watchdogInFlight = false
    private var lastCapturePermission: Bool?
    private var restartedSunshineAfterGrant = false
    private var latestSnapshot: EngineSnapshot?
    /// 换装期间已关闭引擎（失败路径据此决定是否重建运行栈）。
    private var engineStoppedForSwap = false
    /// 检查更新时拉取的 release 条数。
    private static let sunshineReleaseLimit = 20
    private var reconfigUserData: Unmanaged<AppController>?
    private var terminationInProgress = false
    private var terminationReplied = false
    private var terminationFallback: Task<Void, Never>?
    /// 偏好写入串行链（当前仅 ⌘Q 偏好使用）与退出后拒收标记。
    private var preferenceWriteTask: Task<Void, Never>?
    private var acceptsPreferenceWrites = true

    // MARK: - 生命周期

    override init() {
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // SwiftUI 入口下的原 main.swift 职责：菜单栏 App 始终从附件形态启动
        NSApp.setActivationPolicy(.accessory)
        // 启动偏好先注入主线程投影并安装 ⌘Q 监听，不等建屏或 Sunshine
        SettingsCoordinator.shared.model.closeSettingsOnCommandQ = engine.initialCloseSettingsOnCommandQ
        SettingsCoordinator.shared.startQuitKeyMonitor()
        // SettingsLink 直接开窗不经过 showSettings：模型刷新挂窗口出现钩子
        SettingsCoordinator.shared.onSettingsShown = { [weak self] in
            self?.wireScreenCallbacks()
            Task { @MainActor in await self?.writeState() }
        }
        registerReconfigurationCallback()
        Task { @MainActor in
            await self.startEngine()
        }
    }

    /// 就绪路径：注册串流观察者 → 建栈 → 权限引导 → 看门狗。
    @MainActor
    private func startEngine() async {
        await engine.setStreamingObserver { [weak self] _, _ in
            Task { @MainActor in await self?.writeState() }
        }
        await engine.start()
        lastCapturePermission = CapturePermission.granted
        await writeState()

        let phase = latestSnapshot?.phase ?? .starting
        switch phase {
        case .locked:
            Log.info("Sunshine 未获取：进入锁定态，打开设置窗口 Sunshine 页")
            await showSettings(page: .sunshine)
        default:
            if !CapturePermission.granted || !CapturePermission.inputControlGranted {
                Log.info("屏幕捕获/输入控制权限缺失：已打开设置窗口权限页")
                await showSettings(page: .permission)
            }
        }
        startWatchdogOnMain()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationReplied { return .terminateNow }
        guard !terminationInProgress else { return .terminateLater }
        terminationInProgress = true
        acceptsPreferenceWrites = false
        terminationFallback = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            self?.replyToTermination()
        }
        let engine = self.engine
        let pendingPreferenceWrite = preferenceWriteTask
        Task { @MainActor [weak self] in
            if let pendingPreferenceWrite {
                await pendingPreferenceWrite.value
            }
            await engine.shutdown()
            self?.replyToTermination()
        }
        return .terminateLater
    }

    @MainActor
    private func replyToTermination() {
        guard !terminationReplied else { return }
        terminationReplied = true
        terminationFallback?.cancel()
        terminationFallback = nil
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        SettingsCoordinator.shared.stopQuitKeyMonitor()
        if latestSnapshot?.config.keepHostScaling ?? true {
            HostDisplayModeKeeper.restoreAll()   // Moon 销毁后恢复 host 缩放
        }
        watchdog?.invalidate()
        watchdog = nil
        reconfigUserData?.release()
        reconfigUserData = nil
    }

    // MARK: - 快照与刷新

    /// 唯一刷新路径：一次引擎快照驱动面板、设置页与运行态落盘。
    @MainActor
    private func writeState() async {
        let snapshot = await engine.snapshot()
        latestSnapshot = snapshot
        let summaries = screenSummaries(from: snapshot)
        let panel = PanelModel.shared
        panel.phase = Self.phase(from: snapshot.phase)
        panel.summaries = summaries
        panel.busy = busy

        let model = SettingsCoordinator.shared.model
        model.refresh(
            displays: snapshot.config.displays,
            summaries: summaries,
            keepHostScaling: snapshot.config.keepHostScaling,
            disableAudioStreaming: snapshot.config.sunshine.disableAudioStreaming,
            loginItemEnabled: loginItemEnabled,
            lanAddresses: Self.lanAddresses())
        model.sunshineReady = ManagedSunshineStore.isReady()
        model.sunshineInstalledVersion = ManagedSunshineStore.installedVersion()

        await engine.persistState(snapshot)
    }

    private func screenSummaries(from snapshot: EngineSnapshot) -> [ScreenSummary] {
        snapshot.config.displays
            .sorted { $0.slotNumber < $1.slotNumber }
            .map { display in
                let displayID = snapshot.realized[display.id]?.displayID
                let instance = snapshot.instanceStates[display.id]
                let streaming = display.enabled
                    && displayID != nil
                    && (snapshot.streaming[display.id] ?? false)
                let state = ScreenState.resolve(
                    enabled: display.enabled,
                    displayID: displayID,
                    instanceRunning: instance?.running ?? false,
                    streaming: streaming)
                return ScreenSummary(
                    slotID: display.id,
                    name: display.name,
                    slotNumber: display.slotNumber,
                    displayID: displayID,
                    spec: display.spec,
                    enabled: display.enabled,
                    port: display.sunshinePort,
                    state: state,
                    syncStatus: snapshot.syncStatus[display.id] ?? "",
                    instanceStatus: instance?.statusLine ?? "未创建",
                    instanceRunning: instance?.running ?? false)
            }
    }

    private static func phase(from phase: EngineSnapshot.Phase) -> Phase {
        switch phase {
        case .starting: return .starting
        case .locked: return .locked
        case .running: return .running
        case .degraded(let message): return .degraded(message: message)
        }
    }

    /// 菜单整行点击：引擎内完成读取、翻转与应用（失败置面板内联错误）。
    func toggleScreen(slotID: UUID) {
        let name = latestSnapshot?.config.displays.first(where: { $0.id == slotID })?.name
        Task {
            let result = await runBusy { engine in
                try await engine.toggle(slotID: slotID)
            }
            if let result, case .failure(let error) = result {
                Log.error("启用/停用失败：\(error.message)")
                let prefix = name.map { "切换「\($0)」失败" } ?? "切换屏幕失败"
                setPanelError("\(prefix)：\(error.message)")
            }
        }
    }

    // MARK: - 核心动作

    /// 统一忙态入口：主 actor 互斥；阻塞工作由引擎 actor 执行，结束后刷新状态再回调。
    @MainActor
    private func runBusy<T: Sendable>(
        _ work: @escaping @Sendable (DisplayEngine) async throws -> T
    ) async -> Result<T, EngineError>? {
        guard !busy else { return nil }   // 忙态静默忽略（与既有交互一致）
        busy = true
        PanelModel.shared.busy = true
        let engine = self.engine
        let result: Result<T, EngineError>
        do {
            result = .success(try await work(engine))
        } catch let error as EngineError {
            result = .failure(error)
        } catch {
            result = .failure(EngineError(error.localizedDescription))
        }
        await writeState()
        busy = false
        PanelModel.shared.busy = false
        return result
    }

    /// 菜单整行切换失败的错误弹框（标准菜单无内联呈现，恢复旧款 NSAlert）。
    private func setPanelError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "切换屏幕失败"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// 登录项注册状态（通用页开关初值）。
    private var loginItemEnabled: Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    private func resyncAll(handler: @escaping MainActorCompletion) {
        Task {
            _ = await runBusy { engine in await engine.reconcile() }
            handler()
        }
    }

    private func restartAllInstances(handler: @escaping MainActorCompletion) {
        Task {
            _ = await runBusy { engine in await engine.restartAll() }
            handler()
        }
    }

    private func restartSlot(slotID: UUID) {
        Task {
            _ = await runBusy { engine in await engine.restart(slotID: slotID) }
        }
    }

    private func setEnabled(_ display: DisplayConfig, fromMenu: Bool = false) {
        Task {
            let result = await runBusy { engine in
                try await engine.setEnabled(display)
            }
            if let result, case .failure(let error) = result {
                Log.error("启用/停用失败：\(error.message)")
                if fromMenu {
                    setPanelError("切换「\(display.name)」失败：\(error.message)")
                } else {
                    SettingsCoordinator.shared.model.reportError(display.id, error.message)
                }
            }
        }
    }

    private func deleteSlot(_ display: DisplayConfig) {
        Task {
            let result = await runBusy { engine in
                try await engine.delete(display)
            }
            if let result, case .failure(let error) = result {
                Log.error("删除失败：\(error.message)")
                SettingsCoordinator.shared.model.reportError(display.id, error.message)
            }
        }
    }

    private func applySlotEdit(_ newDisplay: DisplayConfig, report: @escaping @MainActor (String?) -> Void) {
        Task {
            let result = await runBusy { engine in
                try await engine.applyEdit(newDisplay)
            }
            if let result {
                switch result {
                case .success:
                    report(nil)   // 成功：关窗（与添加模式一致）
                case .failure(let error):
                    Log.error("应用修改失败：\(error.message)")
                    report(error.message)
                }
            }
        }
    }

    /// 添加屏幕：校验 → 分配编号/端口 → 建屏起实例（引擎内完成）。
    private func addScreen(_ candidate: DisplayConfig, report: @escaping @MainActor (String?) -> Void) {
        Task {
            let result = await runBusy { engine in
                try await engine.addScreen(candidate)
            }
            if let result {
                switch result {
                case .success:
                    report(nil)   // 成功：关闭添加窗口
                case .failure(let error):
                    Log.error("新增屏幕失败：\(error.message)")
                    report(error.message)
                }
            }
        }
    }

    /// 禁用音频串流（设置通用页）：引擎内判断值变并收敛（精确到实例）。
    private func toggleAudioStreaming(disabled: Bool) {
        Task {
            _ = await runBusy { engine in await engine.setAudioStreamingDisabled(disabled) }
        }
    }

    // MARK: - Sunshine 受管安装

    /// 检查更新：拉取可用版本列表 → 与已装版本比对 → 写结果（设置页）。
    @MainActor
    private func checkSunshineUpdates() {
        let model = SettingsCoordinator.shared.model
        guard model.sunshineCheckEnabled else { return }
        model.sunshineChecking = true
        model.sunshineMessage = nil
        model.releases = []
        model.sunshineUpdateStatus = nil
        let sunshineStore = self.sunshineStore
        Task.detached(priority: .userInitiated) {
            let outcome: Result<[ManagedSunshineStore.Release], Error>
            do {
                outcome = .success(try await sunshineStore.fetchReleases(limit: Self.sunshineReleaseLimit))
            } catch {
                outcome = .failure(error)
            }
            await MainActor.run {
                model.sunshineChecking = false
                switch outcome {
                case .failure(let error):
                    model.sunshineMessage = "检查更新失败：" + error.localizedDescription
                case .success(let releases):
                    let installable = ManagedSunshineStore.installableReleases(in: releases)
                    guard !installable.isEmpty else {
                        model.sunshineMessage = "没有可用的受支持版本（最低 \(ManagedSunshineStore.minimumSupportedVersion)）"
                        return
                    }
                    model.releases = installable
                    if !installable.contains(where: { $0.tag == model.selectedVersion }) {
                        model.selectedVersion = installable.first?.tag ?? ""
                    }
                    self.recomputeSunshineStatus()
                }
            }
        }
    }

    /// 安装/更新受管 Sunshine：下载 → 验签 → 停运行栈 → 原子换装 → 重建就绪栈。
    @MainActor
    private func acquireSunshine(tag: String) {
        let model = SettingsCoordinator.shared.model
        guard model.sunshineCheckEnabled else { return }
        model.acquirePhase = .fetching
        model.acquireDone = 0
        model.acquireTotal = 0
        model.acquireMessage = nil
        model.sunshineAcquireSucceeded = false
        let sunshineStore = self.sunshineStore
        let engine = self.engine
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let acquireTag = tag.isEmpty ? nil : tag
            do {
                let staged = try await sunshineStore.acquire(tag: acquireTag) { phase, done, total in
                    Task { @MainActor in
                        model.acquirePhase = phase
                        model.acquireDone = done
                        model.acquireTotal = total
                    }
                }
                await engine.shutdown()
                await MainActor.run {
                    self.watchdog?.invalidate()
                    self.watchdog = nil
                    self.latestSnapshot = nil
                    self.engineStoppedForSwap = true
                    model.acquirePhase = .swapping
                }
                try sunshineStore.swapIn(stagedBundle: staged)
                UserDefaults.standard.set(true, forKey: "sunshine.migrationDone")
                await engine.start()
                await self.writeState()
                await MainActor.run {
                    self.startWatchdogOnMain()
                    self.engineStoppedForSwap = false
                    model.acquirePhase = nil
                    model.sunshineAcquireSucceeded = true
                    model.acquireMessage = "已安装" + (ManagedSunshineStore.installedVersion().map { " v\($0)" } ?? "")
                    self.recomputeSunshineStatus()
                }
            } catch {
                let message = error.localizedDescription
                // 换装阶段失败时引擎已关闭：恢复运行栈，失败后可直接重试
                let wasStopped = await MainActor.run { () -> Bool in
                    let stopped = self.engineStoppedForSwap
                    self.engineStoppedForSwap = false
                    return stopped
                }
                if wasStopped {
                    await engine.start()
                    await MainActor.run { self.startWatchdogOnMain() }
                }
                await self.writeState()
                await MainActor.run {
                    model.acquirePhase = nil
                    model.acquireMessage = "安装失败：" + message
                    self.recomputeSunshineStatus()
                }
            }
        }
    }

    /// 按当前可用列表与受管副本状态重算检查结论与设置页文案。
    @MainActor
    private func recomputeSunshineStatus() {
        let model = SettingsCoordinator.shared.model
        let installedTag = ManagedSunshineStore.isReady()
            ? ManagedSunshineStore.installedVersion().map { "v" + $0 }
            : nil
        let status = ManagedSunshineStore.updateStatus(installedTag: installedTag, releases: model.releases)
        model.sunshineUpdateStatus = status
        model.sunshineMessage = Self.sunshineStatusMessage(status)
    }

    /// 检查结论 → 设置页结果文案。
    private static func sunshineStatusMessage(_ status: ManagedSunshineStore.UpdateStatus?) -> String? {
        switch status {
        case .notInstalled(let latestTag):
            return "最新版本 \(latestTag)，可安装"
        case .updateAvailable(_, let latestTag):
            return "有新版本 \(latestTag)"
        case .upToDate(let installedTag, _):
            return "已是最新版本 \(installedTag)"
        case .installedAhead(let installedTag, let latestTag):
            return "异常：已安装版本 \(installedTag) 晚于最新发布 \(latestTag)，可点「强制更新」重新安装或换到其他版本"
        case .none:
            return nil
        }
    }

    // MARK: - 非受管 Sunshine 进程

    /// 扫描非受管 Sunshine 进程（外部安装 + 上次运行遗留的受管实例孤儿）。
    @MainActor
    private func scanStraySunshine() {
        let model = SettingsCoordinator.shared.model
        guard model.strayScanState == .idle else { return }
        model.strayScanState = .scanning
        model.strayMessage = nil
        let engine = self.engine
        Task.detached(priority: .userInitiated) {
            let managedPIDs = await engine.runningInstancePIDs()
            let processes = SunshineProcessSweeper.scan(
                managedRoot: Paths.sunshineInstancesDirectory.path,
                runningManagedPIDs: managedPIDs)
            await MainActor.run {
                model.strayProcesses = processes
                model.strayScanState = .idle
                model.strayMessage = processes.isEmpty ? "未发现非受管 Sunshine 进程" : nil
            }
        }
    }

    /// 结束一个已确认的遗留/外部 Sunshine 进程（先 SIGTERM，未退再 SIGKILL）。
    @MainActor
    private func terminateStraySunshine(pid: Int32) {
        let model = SettingsCoordinator.shared.model
        guard model.strayScanState == .idle,
              let process = model.strayProcesses.first(where: { $0.pid == pid }) else { return }
        model.strayScanState = .terminating(pid)
        model.strayMessage = nil
        Task.detached(priority: .userInitiated) {
            let outcome = SunshineProcessSweeper.terminate(
                pid: pid, expectedPath: process.executablePath)
            await MainActor.run {
                model.strayScanState = .idle
                switch outcome {
                case .graceful:
                    model.strayProcesses.removeAll { $0.pid == pid }
                    model.strayMessage = "已结束 pid \(pid)（SIGTERM）" + Self.strayRestoreHint
                case .escalated:
                    model.strayProcesses.removeAll { $0.pid == pid }
                    model.strayMessage = "已强制结束 pid \(pid)（SIGKILL）" + Self.strayRestoreHint
                case .vanished:
                    model.strayProcesses.removeAll { $0.pid == pid }
                    model.strayMessage = "进程已退出"
                case .accessDenied:
                    model.strayMessage = "无权限结束 pid \(pid)"
                case .identityChanged:
                    model.strayMessage = "进程已变化，未发送信号；请重新扫描"
                case .stillRunning:
                    model.strayMessage = "强制结束未生效，pid \(pid) 仍在运行"
                }
            }
        }
    }

    /// 结束遗留进程后的后续提示：端口释放需手动重启对应屏实例。
    private static let strayRestoreHint = "；若它占着某屏端口族，可在屏幕管理页对该屏点「重启串流」"

    // MARK: - 诊断与登录项

    /// 诊断页数据源：取快照构建上下文 → 后台跑检查 → 主 actor 回调。
    private func runDiagnostics(completion: @escaping @MainActor ([DiagnosticsModel.CheckSection]) -> Void) {
        Task {
            let snapshot = await engine.snapshot()
            let context = DiagnosticsModel.Context(
                screens: snapshot.config.displays
                    .sorted { $0.slotNumber < $1.slotNumber }
                    .map { display in
                    let displayID = snapshot.realized[display.id]?.displayID
                    return DiagnosticsModel.ScreenDiagnostics(
                        name: display.name,
                        slotID: display.id,
                        displayID: displayID,
                        isLive: displayID.map { snapshot.activeDisplayIDs.contains($0) } ?? false,
                        spec: display.spec,
                        port: display.sunshinePort,
                        enabled: display.enabled,
                        syncStatus: snapshot.syncStatus[display.id] ?? "")
                })
            let sections = await Task.detached(priority: .userInitiated) {
                DiagnosticsModel.runChecks(context: context)
            }.value
            completion(sections)
        }
    }

    /// ⌘Q 偏好：投影已在开关 binding 即时更新，落盘按变更顺序串行；退出开始后拒收新修改。
    private func setCloseSettingsOnCommandQ(_ enabled: Bool) {
        guard acceptsPreferenceWrites else { return }
        SettingsCoordinator.shared.model.closeSettingsOnCommandQ = enabled
        let previous = preferenceWriteTask
        let engine = self.engine
        preferenceWriteTask = Task {
            if let previous {
                await previous.value
            }
            await engine.setCloseSettingsOnCommandQ(enabled)
        }
    }

    /// 开机自启（设置通用页唯一入口；失败弹框提示安装场景限制）。
    private func setLoginItem(_ enabled: Bool) {
        guard #available(macOS 13.0, *) else { return }
        let service = SMAppService.mainApp
        do {
            if enabled, service.status != .enabled {
                try service.register()
            } else if !enabled, service.status == .enabled {
                try service.unregister()
            }
        } catch {
            let message = error.localizedDescription + "\n\n从 swift run 直接启动无法注册登录项；请先用 scripts/install-app.sh 安装为 App。"
            SettingsCoordinator.shared.model.loginItemAlert = message
        }
        Task { await writeState() }
    }

    // MARK: - 扩展屏幕管理（SwiftUI 三窗：列表 / 修改 / 配对）

    @MainActor
    private func showSettings(page: SettingsPage? = nil) async {
        wireScreenCallbacks()
        await writeState()
        SettingsCoordinator.shared.showSettings(page: page)
    }

    @MainActor
    private func wireScreenCallbacks() {
        let model = SettingsCoordinator.shared.model
        model.callbacks = ScreenCallbacks(
            toggleEnabled: { [weak self] display, fromMenu in self?.setEnabled(display, fromMenu: fromMenu) },
            restartSlot: { [weak self] slotID in self?.restartSlot(slotID: slotID) },
            openWebUI: { port in
                if let url = URL(string: "https://localhost:\(port)") {
                    NSWorkspace.shared.open(url)
                }
            },
            deleteSlot: { [weak self] display in self?.deleteSlot(display) },
            applyEdit: { [weak self] candidate, reportError in
                self?.applySlotEdit(candidate, report: reportError)
            },
            applyAdd: { [weak self] candidate, reportError in
                self?.addScreen(candidate, report: reportError)
            },
            setKeepHostScaling: { [weak self] enabled in
                guard let self else { return }
                Task {
                    await self.engine.setKeepHostScaling(enabled)
                    await self.writeState()
                }
            },
            setDisableAudioStreaming: { [weak self] disabled in self?.toggleAudioStreaming(disabled: disabled) },
            setCloseSettingsOnCommandQ: { [weak self] enabled in self?.setCloseSettingsOnCommandQ(enabled) },
            setLoginItem: { [weak self] enabled in self?.setLoginItem(enabled) },
            restartAllInstances: { [weak self] handler in self?.restartAllInstances(handler: handler) },
            resyncAll: { [weak self] handler in self?.resyncAll(handler: handler) },
            requestCapturePermission: { CapturePermission.request() },
            requestInputControlPermission: { CapturePermission.requestInputControl() },
            openCaptureSystemSettings: {
                if let url = URL(string: "x-apple.systempreferences:com.apple.settings.privacy?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            },
            openDisplaySystemSettings: {
                // macOS 13+ 显示器面板由 ExtensionKit 扩展承载（旧偏好面板标识作为回退）
                let identifiers = [
                    "com.apple.Displays-Settings.extension",
                    "com.apple.preference.displays",
                ]
                for identifier in identifiers {
                    if let url = URL(string: "x-apple.systempreferences:\(identifier)"),
                       NSWorkspace.shared.open(url) {
                        break
                    }
                }
            },
            resetDefaultSunshineScreen: { [weak self] in
                self?.resetDefaultSunshineScreenSelection()
            })
        model.sunshineCallbacks = SunshineCallbacks(
            acquire: { [weak self] tag in self?.acquireSunshine(tag: tag) },
            checkUpdates: { [weak self] in self?.checkSunshineUpdates() },
            scanStraySunshine: { [weak self] in self?.scanStraySunshine() },
            terminateStraySunshine: { [weak self] pid in self?.terminateStraySunshine(pid: pid) })
        model.diagnosticsProvider = { [weak self] completion in
            self?.runDiagnostics(completion: completion)
        }
        model.permissionProvider = { [weak self] in
            guard self != nil else { return nil }
            return PermissionStatusSnapshot(
                captureGranted: CapturePermission.granted,
                inputGranted: CapturePermission.inputControlGranted)
        }
    }

    // MARK: - 默认屏幕重置与工具

    /// 重置用户默认 Sunshine 的屏幕选择（唯一触碰用户默认 conf 的路径）。
    @MainActor
    private func resetDefaultSunshineScreenSelection() {
        let model = SettingsCoordinator.shared.model
        guard !model.resetDefaultScreenBusy else { return }
        model.resetDefaultScreenBusy = true
        Task.detached(priority: .userInitiated) {
            let outcome: Result<DefaultSunshineReset.Outcome, Error>
            do {
                outcome = .success(try DefaultSunshineReset.perform())
            } catch {
                outcome = .failure(error)
            }
            await MainActor.run {
                model.resetDefaultScreenBusy = false
                switch outcome {
                case .success(.changed):
                    model.resetDefaultScreenMessage =
                        "已移除 output_name。若 Sunshine 正在运行，请在方便时自行重启 Sunshine。"
                case .success(.unchanged):
                    model.resetDefaultScreenMessage = "未发现手动选定的屏幕（无需更改）。"
                case .failure(let error):
                    Log.error("重置默认屏幕选择失败：\(error.localizedDescription)")
                    model.resetDefaultScreenMessage = "重置失败：\(error.localizedDescription)"
                }
            }
        }
    }

    /// 自动命名：Moon N 跳过已用名的最小 N
    static func nextAutoName(used: Set<String>) -> String {
        var n = 1
        while used.contains("Moon \(n)") {
            n += 1
        }
        return "Moon \(n)"
    }

    /// 全部有效 IPv4 地址（回环除外；物理网卡 en* 优先排序，去重保序）。
    static func lanAddresses() -> [String] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else { return [] }
        defer { freeifaddrs(ifaddr) }
        var physical: [String] = []
        var others: [String] = []
        var seen = Set<String>()
        var ptr = ifaddr
        while let current = ptr {
            let ifa = current.pointee
            if let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    if ip != "127.0.0.1", !seen.contains(ip) {
                        seen.insert(ip)
                        if String(cString: ifa.ifa_name).hasPrefix("en") {
                            physical.append(ip)
                        } else {
                            others.append(ip)
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return physical + others
    }

    /// 剪贴板写入（W1 IP 复制 / W3 凭据复制共用）。
    static func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - 显示器重配置回调 + 看门狗

    private func registerReconfigurationCallback() {
        guard reconfigUserData == nil else { return }
        let userData = Unmanaged.passRetained(self)
        reconfigUserData = userData
        CGDisplayRegisterReconfigurationCallback(
            { _, flags, userInfo in
                guard let userInfo else { return }
                let controller = Unmanaged<AppController>.fromOpaque(userInfo).takeUnretainedValue()
                Task { @MainActor in
                    controller.handleReconfiguration(flags)
                }
            },
            userData.toOpaque())
    }

    @MainActor
    private func handleReconfiguration(_ flags: CGDisplayChangeSummaryFlags) {
        if flags.contains(.removeFlag) || flags.contains(.disabledFlag) {
            // 差异收敛自然定位丢失槽位并只重建该槽（D10：停用屏不复活）
            guard !busy, latestSnapshot?.phase == .running else { return }
            Task {
                _ = await runBusy { engine in await engine.reconcile() }
            }
        }
        // 拓扑落定即恢复 host 缩放（低 DPI 闪烁窗口 ~0.5s → ~50ms）
        if flags.contains(.addFlag) || flags.contains(.enabledFlag)
            || flags.contains(.removeFlag) || flags.contains(.setMainFlag)
            || flags.contains(.movedFlag) {
            Task { await engine.topologyChanged() }
        }
    }

    private func startWatchdogOnMain() {
        // 必须在主线程调度：Timer 挂在主 run loop 才会触发。
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.busy, !self.watchdogInFlight else { return }
                self.watchdogInFlight = true
                Task { @MainActor in
                    _ = await self.runBusy { engine in await engine.watchdogTick() }
                    self.watchdogInFlight = false
                    self.checkCapturePermissionGrant()
                }
            }
        }
    }

    @MainActor
    private func checkCapturePermissionGrant() {
        // 屏幕捕获授权完成 → 重启全部运行中实例（启动期编码器探测需要权限）
        let granted = CapturePermission.granted
        if !restartedSunshineAfterGrant, lastCapturePermission == false, granted {
            restartedSunshineAfterGrant = true
            lastCapturePermission = granted
            Log.info("屏幕捕获权限已授予，重启全部实例重跑编码器探测")
            restartAllInstances(handler: {})
        }
    }
}
