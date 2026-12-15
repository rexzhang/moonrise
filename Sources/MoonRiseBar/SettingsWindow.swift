// SettingsWindow.swift — MoonRise 设置窗口：SwiftUI Settings 场景承载（tab = 标准工具栏 tab），
// 本文件含页面定义 / 状态模型 / 通用构件 / 六页面视图 / 场景窗口协调器（SettingsCoordinator：
// 场景窗口登记与居中、内容驱动高度、激活策略随窗口开关切换 .regular / .accessory）。

import AppKit
import Combine
import CoreServices
import SwiftUI
import MoonRiseCore

// MARK: - 页面定义

enum SettingsPage: String, CaseIterable, Identifiable {
    case general
    case screens
    case sunshine
    case permission
    case diagnostics
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用"
        case .screens: return "屏幕管理"
        case .sunshine: return "Sunshine"
        case .permission: return "权限"
        case .diagnostics: return "诊断"
        case .about: return "关于"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .screens: return "rectangle.on.rectangle"
        case .sunshine: return "arrow.down.circle"
        case .permission: return "lock.shield"
        case .diagnostics: return "stethoscope"
        case .about: return "info.circle"
        }
    }
}

/// 场景窗口角色：由各 SwiftUI 场景根部的探针显式声明，协调器据此登记真实 NSWindow。
enum SceneWindowRole: Hashable {
    case settings
    case edit(UUID?)
    case pairing(UUID?)
    case add
    case install
}

/// 无界面探针：视图进入窗口时把宿主 NSWindow 交给 SettingsCoordinator 登记。
/// 不读标题、不改 SwiftUI 的窗口标识或 delegate，也不依赖 occlusion 可见性。
struct SceneWindowProbe: NSViewRepresentable {
    let role: SceneWindowRole

    func makeNSView(context: Context) -> SceneWindowProbeView {
        let view = SceneWindowProbeView()
        view.role = role
        return view
    }

    func updateNSView(_ nsView: SceneWindowProbeView, context: Context) {
        guard nsView.role != role else { return }
        nsView.role = role
        if let window = nsView.window {
            SettingsCoordinator.shared.registerSceneWindow(window, role: role)
        }
    }
}

final class SceneWindowProbeView: NSView {
    var role: SceneWindowRole = .settings

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        SettingsCoordinator.shared.registerSceneWindow(window, role: role)
    }
}

// MARK: - 行内动作接线（AppController 组装）

/// 零参主线程完成回调（任务完成后回到主 actor 执行）。
typealias MainActorCompletion = @MainActor () -> Void

struct ScreenCallbacks {
    /// 启用/停用（第二参：来自菜单行——失败走错误弹框；来自卡片——失败就地报错）。
    var toggleEnabled: ((DisplayConfig, Bool) -> Void)?
    var restartSlot: ((UUID) -> Void)?
    var openWebUI: ((Int) -> Void)?
    var deleteSlot: ((DisplayConfig) -> Void)?
    /// 应用修改（结果回调：非 nil = 失败原因就地报错；nil = 成功，窗口自行关闭）。
    var applyEdit: ((DisplayConfig, @escaping @MainActor (String?) -> Void) -> Void)?
    /// 应用添加（结果回调语义同上；编号/命名/端口由 AppController 分配）。
    var applyAdd: ((DisplayConfig, @escaping @MainActor (String?) -> Void) -> Void)?
    var setKeepHostScaling: ((Bool) -> Void)?
    var setDisableAudioStreaming: ((Bool) -> Void)?
    /// 设置窗口聚焦时 ⌘Q 仅关闭窗口的偏好（由 AppController 串行落盘）。
    var setCloseSettingsOnCommandQ: ((Bool) -> Void)?
    var setLoginItem: ((Bool) -> Void)?
    /// 维护动作：completion 在动作完成后主线程回调（通用页反馈闭环）。
    var restartAllInstances: ((@escaping MainActorCompletion) -> Void)?
    var resyncAll: ((@escaping MainActorCompletion) -> Void)?
    var requestCapturePermission: (() -> Void)?
    var requestInputControlPermission: (() -> Void)?
    var openCaptureSystemSettings: (() -> Void)?
    /// 打开系统设置 → 显示器（屏幕管理页指引入口）。
    var openDisplaySystemSettings: (() -> Void)?
    /// 重置用户默认 Sunshine 的屏幕选择（移除默认 conf 的 output_name；需用户确认）。
    var resetDefaultSunshineScreen: (() -> Void)?
}

/// Sunshine 页行内动作接线（AppController 组装）。
struct SunshineCallbacks {
    /// 安装/更新受管 Sunshine（参数 = 安装目标 tag）。
    var acquire: ((String) -> Void)?
    /// 检查更新（手动；同时获取可用版本列表）。
    var checkUpdates: (() -> Void)?
    /// 扫描非受管 Sunshine 进程（外部安装 + 上次运行遗留的受管实例孤儿）。
    var scanStraySunshine: (() -> Void)?
    /// 结束指定 pid（调用方已在界面上确认）。
    var terminateStraySunshine: ((Int32) -> Void)?
}

/// 权限页状态快照（主线程每秒采集）。
struct PermissionStatusSnapshot {
    let captureGranted: Bool
    let inputGranted: Bool
}

// MARK: - 状态模型

@MainActor
final class SettingsModel: ObservableObject {
    @Published var page: SettingsPage = .screens
    @Published var displays: [DisplayConfig] = []
    @Published var summaries: [AppController.ScreenSummary] = []
    @Published var keepHostScaling = true
    @Published var disableAudioStreaming = false
    /// ⌘Q 仅关闭设置窗口（启动时从持久化偏好注入，之后只随开关变更，不被周期快照回写）
    @Published var closeSettingsOnCommandQ = true
    @Published var loginItemEnabled = false
    @Published var lanAddresses: [String] = []
    @Published var errors: [UUID: String] = [:]
    var callbacks = ScreenCallbacks()
    /// 诊断页数据源：主线程快照 → 后台检查 → 主线程回调（AppController 提供）。
    var diagnosticsProvider: ((@escaping @MainActor ([DiagnosticsModel.CheckSection]) -> Void) -> Void)?
    /// 权限页数据源（AppController 提供，主线程采集）。
    var permissionProvider: (() -> PermissionStatusSnapshot?)?
    /// 权限页快照（模型按秒轮询刷新，视图只读）。
    @Published var permissionSnapshot = PermissionStatusSnapshot(
        captureGranted: false, inputGranted: false)
    private var permissionPollTask: Task<Void, Never>?
    /// 当前页实测内容高度（页面直报；preference 不穿透 TabView，根视图据此定窗口高）。
    @Published var pageContentHeight: CGFloat = 0
    // MARK: Sunshine 页状态（writeState / 检查 / 安装流程驱动）
    @Published var sunshineReady = true
    @Published var sunshineInstalledVersion: String?
    /// 可用版本列表（检查后填入；空 = 未取到）。
    @Published var releases: [ManagedSunshineStore.Release] = []
    /// 检查结论（nil = 尚未检查、检查失败或可用列表为空）。
    @Published var sunshineUpdateStatus: ManagedSunshineStore.UpdateStatus?
    /// 检查更新进行中（检查按钮禁用）。
    @Published var sunshineChecking = false
    /// 安装目标（弹窗下拉的选中项；由检查结果与弹窗维护）。
    @Published var selectedVersion = ""
    /// 安装进度阶段与非 nil 即进行中。
    @Published var acquirePhase: ManagedSunshineStore.Phase?
    @Published var acquireDone: Int64 = 0
    @Published var acquireTotal: Int64 = 0
    /// 安装结果（弹窗显示）。
    @Published var acquireMessage: String?
    /// 本次安装成功（弹窗主按钮变「完成」）。
    @Published var sunshineAcquireSucceeded = false
    /// 检查结果（设置页版本组下方显示）。
    @Published var sunshineMessage: String?

    /// 非受管进程：扫描与结束互斥的状态机。
    enum StrayScanState: Equatable {
        case idle
        case scanning
        case terminating(Int32)
    }

    @Published var strayScanState: StrayScanState = .idle
    @Published var strayProcesses: [SunshineProcessInfo] = []
    @Published var strayMessage: String?

    var strayBusy: Bool { strayScanState != .idle }

    /// 安装/更新入口标题（设置页与安装弹窗共用）。
    var sunshineActionTitle: String {
        ManagedSunshineStore.actionTitle(
            status: sunshineUpdateStatus, isInstalled: sunshineReady,
            isAcquiring: acquirePhase != nil)
    }

    /// 入口可点击：取得可用列表且不在检查中；安装进行中保持可点（重新打开弹窗）。
    var sunshineActionEnabled: Bool {
        guard !sunshineChecking else { return false }
        if acquirePhase != nil { return true }
        return !releases.isEmpty
    }

    /// 「检查」可点击：不动检查与安装同时进行。
    var sunshineCheckEnabled: Bool {
        !sunshineChecking && acquirePhase == nil
    }
    /// 重置默认 Sunshine 屏幕选择：执行中（本按钮禁用）与结果消息（该行 .alert 呈现）。
    @Published var resetDefaultScreenBusy = false
    @Published var resetDefaultScreenMessage: String?
    /// 登录项设置失败弹窗文案（通用页 .alert 呈现）。
    @Published var loginItemAlert: String?
    var sunshineCallbacks = SunshineCallbacks()

    func reportContentSize(_ size: CGSize, for page: SettingsPage) {
        guard size.height.isFinite, size.height > 0 else { return }
        // 只收当前页报告：切页瞬间旧页的迟到布局报告不得覆盖新页高度
        guard self.page == page else { return }
        pageContentHeight = size.height
    }

    func refresh(displays: [DisplayConfig],
                 summaries: [AppController.ScreenSummary],
                 keepHostScaling: Bool,
                 disableAudioStreaming: Bool,
                 loginItemEnabled: Bool,
                 lanAddresses: [String]) {
        self.displays = displays
        self.summaries = summaries
        self.keepHostScaling = keepHostScaling
        self.disableAudioStreaming = disableAudioStreaming
        self.loginItemEnabled = loginItemEnabled
        self.lanAddresses = lanAddresses
    }

    func summary(for slotID: UUID) -> AppController.ScreenSummary? {
        summaries.first { $0.slotID == slotID }
    }

    /// 维护动作执行状态（通用页「重启全部实例」/「重新同步」的反馈闭环）。
    @Published var maintenanceBusy = false
    @Published var maintenanceMessage: String?

    /// 维护动作统一反馈：忙 → 完成 → 5 秒消退。
    func runMaintenance(_ action: ((@escaping MainActorCompletion) -> Void)?) {
        guard !maintenanceBusy, let action else { return }
        maintenanceBusy = true
        maintenanceMessage = "执行中…"
        action { [weak self] in
            self?.maintenanceBusy = false
            self?.maintenanceMessage = "已完成"
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                if self?.maintenanceMessage == "已完成" {
                    self?.maintenanceMessage = nil
                }
            }
        }
    }

    /// 权限快照轮询（权限页生命周期驱动；采集节奏归 store，视图只渲染）。
    func startPermissionPolling() {
        permissionPollTask?.cancel()
        permissionPollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refreshPermissionSnapshot()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stopPermissionPolling() {
        permissionPollTask?.cancel()
        permissionPollTask = nil
    }

    private func refreshPermissionSnapshot() {
        if let snapshot = permissionProvider?() {
            permissionSnapshot = snapshot
        }
    }

    /// 行内动作失败：卡片内就地错误行，保留至下次动作或 5s。
    func reportError(_ slotID: UUID, _ message: String) {
        errors[slotID] = message
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if self?.errors[slotID] == message {
                self?.errors[slotID] = nil
            }
        }
    }
}

// MARK: - 场景窗口协调器

/// 设置 / 修改 / 添加 / 配对 / 安装窗口均由 SwiftUI 场景创建，AppKit 侧负责登记与设置窗口尺寸：
/// 场景窗口出现时打上 moonrise. 标识（激活策略判定与居中观察者靠它过滤）；设置窗口高度
/// 跟随当前页实测内容（Settings 场景窗口不随内容理想尺寸重排，须 setFrame）；最后一个
/// 窗口关闭后回到纯菜单栏形态。
@MainActor
final class SettingsCoordinator {
    static let shared = SettingsCoordinator()
    let model = SettingsModel()

    /// 场景根探针登记的窗口；按 NSWindow 对象身份去重，弱持有。
    private struct SceneRegistration {
        weak var window: NSWindow?
        let role: SceneWindowRole
    }

    /// 一次显式打开请求：合并连点，带来源与截止时间，避免迟到回调抢焦点。
    private struct OpenRequest {
        let id: UUID
        let page: SettingsPage?
        let sourceAppPID: pid_t?
        let deadline: Date
        var didRaise: Bool
        var succeeded: Bool
    }

    private weak var settingsWindow: NSWindow?
    private var settingsClosed = true
    private var registrations: [ObjectIdentifier: SceneRegistration] = [:]
    private var openRequest: OpenRequest?
    private var openWorkItems: [DispatchWorkItem] = []
    private var appIsRegular = false
    /// nonisolated(unsafe)：仅 deinit（非隔离）读取以移除观察者，写入全部在主 actor。
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    /// 本地快捷键监听令牌；仅 deinit 读取以移除监听。
    nonisolated(unsafe) private var quitKeyMonitor: Any?
    /// 已消费的退出组合键物理键码：继续消费长按产生的自动重复，直到抬键或下一次独立按下。
    private var consumedQuitKeyCode: UInt16?
    private var heightCancellables: Set<AnyCancellable> = []
    /// 设置窗口出现（登记）时的钩子：AppController 在此刷新回调接线与页面数据。
    var onSettingsShown: (() -> Void)?

    private init() {
        // 设置窗口高度跟随页内容（页切换 / 行内内容变化）
        model.$pageContentHeight
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.syncSettingsWindowSize()
                }
            }
            .store(in: &heightCancellables)
        // 窗口尺寸变化（内容驱动）后自动居中（用户改宽的设置窗口不干预）。
        observeWindow(NSWindow.didResizeNotification) { [weak self] window in
            self?.handleWindowResize(window)
        }
        // 最后一个 MoonRise 窗口关闭 → 回到纯菜单栏形态（.accessory）。
        observeWindow(NSWindow.willCloseNotification) { [weak self] window in
            self?.handleWindowWillClose(window)
        }
        // SwiftUI 关闭 Settings 窗口后可能复用同一 NSWindow 重开且不再运行场景探针：
        // 重新成为 key 时补登记，避免协调器停留在 settingsClosed。
        observeWindow(NSWindow.didBecomeKeyNotification) { [weak self] window in
            self?.handleWindowBecameKey(window)
        }
    }

    /// 注册窗口通知观察者：回调固定在主队列，取出窗口引用后回到主 actor 执行。
    private func observeWindow(
        _ name: Notification.Name,
        handler: @escaping @MainActor (NSWindow?) -> Void
    ) {
        observers.append(NotificationCenter.default.addObserver(
            forName: name, object: nil, queue: .main
        ) { note in
            // NSWindow 是主 actor 类型（Sendable）；Notification 本身非 Sendable，
            // 不能整体发送进主 actor 闭包，故只取窗口引用再回到主 actor。
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                handler(window)
            }
        })
    }

    // MARK: - 键盘（⌘Q）

    /// 注册应用内按键监听：仅设置窗口聚焦且偏好开启时把 ⌘Q 转为关闭窗口。
    func startQuitKeyMonitor() {
        guard quitKeyMonitor == nil else { return }
        quitKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                self?.handleQuitKeyEvent(event) ?? false
            }
            return handled ? nil : event
        }
    }

    /// 移除按键监听（提交退出时调用）。
    func stopQuitKeyMonitor() {
        if let quitKeyMonitor {
            NSEvent.removeMonitor(quitKeyMonitor)
            self.quitKeyMonitor = nil
        }
        consumedQuitKeyCode = nil
    }

    private func handleQuitKeyEvent(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyUp:
            if consumedQuitKeyCode == event.keyCode {
                consumedQuitKeyCode = nil
            }
            return false
        case .keyDown:
            // 长按自动重复：已关窗后继续吞掉同一键，避免触发菜单退出
            if event.isARepeat {
                return consumedQuitKeyCode == event.keyCode
            }
            consumedQuitKeyCode = nil
            guard model.closeSettingsOnCommandQ,
                  NSApp.isActive,
                  NSApp.modalWindow == nil,
                  let window = settingsWindow,
                  !settingsClosed,
                  window.isKeyWindow,
                  window.attachedSheet == nil,
                  registrations[ObjectIdentifier(window)]?.role == .settings,
                  isCommandQ(event)
            else { return false }
            consumedQuitKeyCode = event.keyCode
            window.performClose(nil)
            return true
        default:
            return false
        }
    }

    /// 仅含 Command 的修饰键（忽略 Caps Lock），且按当前键盘布局在 Command 下生成 q。
    private func isCommandQ(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.subtracting(.capsLock) == .command else { return false }
        return event.characters?.lowercased() == "q"
    }

    // MARK: - 场景窗口登记

    /// SwiftUI 场景根部的探针在视图进入窗口后调用；只按显式角色与对象身份登记。
    func registerSceneWindow(_ window: NSWindow, role: SceneWindowRole) {
        let key = ObjectIdentifier(window)
        if let existing = registrations[key], existing.role == role { return }
        registrations[key] = SceneRegistration(window: window, role: role)
        switch role {
        case .settings:
            let wasClosed = settingsClosed || settingsWindow !== window
            settingsWindow = window
            settingsClosed = false
            centerOnMainScreen(window)
            syncSettingsWindowSize()
            if wasClosed {
                onSettingsShown?()
            }
            if openRequest != nil {
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window else { return }
                    self.fulfillOpenRequest(window: window)
                }
            } else {
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window, window.isVisible else { return }
                    self.raiseSettingsWindow(window, requestID: nil)
                }
            }
        default:
            centerOnMainScreen(window)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, window.isVisible else { return }
                self.bringChildToFront(window)
            }
        }
    }

    // MARK: - 打开请求

    /// 菜单入口调用：返回 true 表示已登记的设置窗口已接手本次请求（调用方不要再开场景）。
    @discardableResult
    func beginOpenSettings(page: SettingsPage?) -> Bool {
        startOpenRequest(page: page)
        if let window = settingsWindow, !settingsClosed,
           window.isVisible || window.isMiniaturized {
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.fulfillOpenRequest(window: window)
            }
            return true
        }
        setAppRegular()
        scheduleWindowAppearanceCheck()
        return false
    }

    /// 启动阶段无菜单环境的自动打开；沿用场景选择器兼容路径。
    func showSettings(page: SettingsPage? = nil) {
        if beginOpenSettings(page: page) { return }
        openSettingsScene()
    }

    private func startOpenRequest(page: SettingsPage?) {
        cancelOpenRequest()
        let request = OpenRequest(
            id: UUID(),
            page: page,
            sourceAppPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            deadline: Date().addingTimeInterval(2),
            didRaise: false,
            succeeded: false
        )
        openRequest = request
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.openRequest?.id == request.id else { return }
            self.abandonOpenRequest()
        }
        openWorkItems.append(item)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: item)
    }

    private func cancelOpenRequest() {
        openWorkItems.forEach { $0.cancel() }
        openWorkItems.removeAll()
        openRequest = nil
    }

    /// 结束本次请求并复核激活策略；用于放弃、超时与失败路径。
    private func abandonOpenRequest() {
        cancelOpenRequest()
        updateActivationPolicy()
    }

    private func fulfillOpenRequest(window: NSWindow) {
        guard var request = openRequest else { return }
        guard !settingsClosed, Date() < request.deadline else {
            abandonOpenRequest()
            return
        }
        guard !request.didRaise else { return }
        request.didRaise = true
        openRequest = request
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        if let page = request.page {
            model.page = page
            let requestID = request.id
            // 场景 tab 记忆恢复晚于窗口出现时会在恢复时覆盖 selection——0.4s 后补一次。
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.openRequest?.id == requestID, !self.settingsClosed else { return }
                self.model.page = page
            }
            openWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
        }
        raiseSettingsWindow(window, requestID: request.id)
    }

    /// 开窗动作可能在场景窗口出现前返回；有限检查一次，避免依赖 occlusion 或视图重挂载。
    private func scheduleWindowAppearanceCheck() {
        guard let requestID = openRequest?.id else { return }
        for delay in [0.1, 0.35] {
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.openRequest?.id == requestID else { return }
                guard let window = self.settingsWindow, window.isVisible else { return }
                if self.settingsClosed {
                    self.settingsClosed = false
                    let key = ObjectIdentifier(window)
                    if self.registrations[key] == nil {
                        self.registrations[key] = SceneRegistration(window: window, role: .settings)
                    }
                    self.onSettingsShown?()
                }
                self.fulfillOpenRequest(window: window)
            }
            openWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    // MARK: - 置前

    private func raiseSettingsWindow(_ window: NSWindow, requestID: UUID?) {
        setAppRegular()
        if requestID != nil {
            window.collectionBehavior.insert(.fullScreenAuxiliary)
            window.collectionBehavior.insert(.moveToActiveSpace)
            window.orderFrontRegardless()
        } else if !window.isVisible {
            window.orderFrontRegardless()
        }
        if !NSApp.isActive {
            // 协作式激活只保证请求；菜单栏附件态弹出时保留旧 API 作为补救。
            NSApp.activate()
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
        guard let requestID else { return }
        if NSApp.isActive, window.isKeyWindow {
            openRequest?.succeeded = true
        }
        scheduleOpenRetry(requestID: requestID, window: window)
    }

    private func scheduleOpenRetry(requestID: UUID, window: NSWindow) {
        for delay in [0.15, 0.6] {
        let item = DispatchWorkItem { [weak self, weak window] in
            guard let self, let window, self.openRequest?.id == requestID else { return }
            guard let request = self.openRequest, Date() < request.deadline else {
                self.abandonOpenRequest()
                return
            }
            if request.succeeded { return }
            if NSApp.isActive, window.isKeyWindow {
                self.openRequest?.succeeded = true
                return
            }
            // 用户已聚焦另一个已登记的 MoonRise 窗口：放弃本次抢焦点。
            if let key = NSApp.keyWindow, key !== window,
               self.registrations[ObjectIdentifier(key)] != nil {
                self.abandonOpenRequest()
                return
            }
            // 前台 App 从发起请求时的来源切到另一个第三方 App：放弃。
            if let front = NSWorkspace.shared.frontmostApplication,
               front.processIdentifier != getpid(),
               let source = request.sourceAppPID,
               front.processIdentifier != source {
                self.abandonOpenRequest()
                return
            }
            if !NSApp.isActive {
                NSApp.activate()
                NSApp.activate(ignoringOtherApps: true)
            }
            if !window.isVisible {
                window.orderFrontRegardless()
            }
            window.makeKeyAndOrderFront(nil)
        }
        openWorkItems.append(item)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private func bringChildToFront(_ window: NSWindow) {
        setAppRegular()
        if !window.isVisible {
            window.orderFrontRegardless()
        }
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - 激活策略

    private func setAppRegular() {
        guard !appIsRegular else { return }
        NSApp.setActivationPolicy(.regular)
        appIsRegular = NSApp.activationPolicy() == .regular
    }

    private func setAppAccessory() {
        guard appIsRegular else { return }
        NSApp.setActivationPolicy(.accessory)
        // macOS 27 运行时切回附件不再移除 Dock 图标——用 TransformProcessType 强制 Dock 刷新
        var psn = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: UInt32(getpid()))
        TransformProcessType(&psn, ProcessApplicationTransformState(kProcessTransformToUIElementApplication))
        appIsRegular = false
    }

    // MARK: - 窗口事件

    private func handleWindowResize(_ window: NSWindow?) {
        guard let window,
              let registration = registrations[ObjectIdentifier(window)],
              window.isVisible else { return }
        if registration.role == .settings, abs(window.frame.width - 780) > 1 { return }
        centerOnMainScreen(window)
    }

    private func handleWindowBecameKey(_ window: NSWindow?) {
        guard let window, window === settingsWindow, settingsClosed else { return }
        registerSceneWindow(window, role: .settings)
    }

    private func handleWindowWillClose(_ window: NSWindow?) {
        guard let window else { return }
        if window === settingsWindow {
            settingsClosed = true
            cancelOpenRequest()
        }
        registrations.removeValue(forKey: ObjectIdentifier(window))
        // willClose 时窗口仍标记可见——异步等关闭完成后检查
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.updateActivationPolicy(excluding: window)
            }
        }
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        if let quitKeyMonitor {
            NSEvent.removeMonitor(quitKeyMonitor)
        }
    }

    /// 设置窗口尺寸 = 设计定宽 780 + 当前页实测高（+ 标题栏与工具栏 tab 条 80），钳制后居中。
    private func syncSettingsWindowSize() {
        guard let settingsWindow else { return }
        let visible = primaryVisibleFrame()
        // 80 = 标题栏 + 工具栏 tab 条（macOS 27 工具栏 tab 实测）
        let targetHeight = min(max(model.pageContentHeight, 120) + 80, max(320, visible.height - 40))
        let targetWidth: CGFloat = 780
        let frame = settingsWindow.frame
        guard abs(targetHeight - frame.height) > 1 || abs(targetWidth - frame.width) > 1 else { return }
        var target = frame
        target.size = NSSize(width: targetWidth, height: targetHeight)
        target.origin.x = visible.midX - targetWidth / 2
        target.origin.y = visible.midY - targetHeight / 2
        settingsWindow.setFrame(target, display: true, animate: false)
    }

    /// 打开 Settings 场景窗口：SwiftUI 把打开命令挂在其自动安装的主菜单命令上
    /// （macOS 14 起为 showSettingsWindow:，13 为 showPreferencesWindow:——双选择器尝试，
    /// 再退主菜单扫描）。仅用于启动阶段无菜单环境；菜单路径使用 openSettings。
    private func openSettingsScene() {
        let actions = [Selector(("showSettingsWindow:")), Selector(("showPreferencesWindow:"))]
        for action in actions where NSApp.sendAction(action, to: nil, from: nil) {
            return
        }
        if let item = actions.lazy.compactMap(Self.findMenuItem).first,
           let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
            return
        }
        Log.error("设置场景窗口打开失败：主菜单无 Settings 命令")
    }

    private static func findMenuItem(action: Selector) -> NSMenuItem? {
        func walk(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.action == action { return item }
                if let submenu = item.submenu, let hit = walk(submenu) { return hit }
            }
            return nil
        }
        return NSApp.mainMenu.flatMap { walk($0) }
    }

    /// 任一已登记窗口可见期间保持常规 App 形态，全部关闭后回到纯菜单栏形态。
    private func updateActivationPolicy(excluding closing: NSWindow? = nil) {
        guard openRequest == nil else { return }
        let anyVisible = registrations.values.contains { registration in
            guard let window = registration.window, window !== closing else { return false }
            return window.isVisible
        } || (settingsWindow?.isVisible == true && settingsWindow !== closing)
        if !anyVisible {
            setAppAccessory()
        }
    }
}

// MARK: - 布局助手

/// 项目 UI 标准：窗口在主屏可视区内居中（AppKit 窗口 API 要求主 actor）。
@MainActor
func centerOnMainScreen(_ window: NSWindow) {
    let visible = primaryVisibleFrame()
    var frame = window.frame
    frame.origin.x = visible.midX - frame.width / 2
    frame.origin.y = visible.midY - frame.height / 2
    window.setFrame(frame, display: true, animate: false)
}

/// 主屏（origin 0,0 的显示器）可视区（NSScreen 要求主 actor）。
@MainActor
func primaryVisibleFrame() -> NSRect {
    let primary = NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.main
    return primary?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1920, height: 1055)
}

/// 页面内容实测尺寸注入（根视图按 preference 定高；页面自用回调可选）。
struct ContentSizeReporter: ViewModifier {
    var onChange: ((CGSize) -> Void)? = nil

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: ListContentSizeKey.self, value: geo.size)
                }
            )
            .onPreferenceChange(ListContentSizeKey.self) { size in
                onChange?(size)
            }
    }
}

// MARK: - 根视图（SwiftUI 标准 TabView + Tab；定宽 780，高度 = 当前页实测内容，钳屏高）

struct SettingsRootView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        tabs
            .frame(width: 780, height: framedHeight)
            .background(SceneWindowProbe(role: .settings))
    }

    /// 页高钳制：下限 120 只防首次测量前的塌缩；常规高度跟随各页实测内容，
    /// 保证所有页面上下空白一致（= 各页统一的 16pt 边距）。
    private var framedHeight: CGFloat {
        let maxVisible = primaryVisibleFrame().height - 110
        return min(max(model.pageContentHeight, 120), max(120, maxVisible))
    }

    @ViewBuilder
    private var tabs: some View {
        if #available(macOS 15.0, *) {
            TabView(selection: $model.page) {
                Tab("通用", systemImage: "gearshape", value: .general) { pageContent(.general) }
                Tab("屏幕管理", systemImage: "rectangle.on.rectangle", value: .screens) { pageContent(.screens) }
                Tab("Sunshine", systemImage: "arrow.down.circle", value: .sunshine) { pageContent(.sunshine) }
                Tab("权限", systemImage: "lock.shield", value: .permission) { pageContent(.permission) }
                Tab("诊断", systemImage: "stethoscope", value: .diagnostics) { pageContent(.diagnostics) }
                Tab("关于", systemImage: "info.circle", value: .about) { pageContent(.about) }
            }
        } else {
            TabView(selection: $model.page) {
                pageContent(.general)
                    .tabItem { Label("通用", systemImage: "gearshape") }
                    .tag(SettingsPage.general)
                pageContent(.screens)
                    .tabItem { Label("屏幕管理", systemImage: "rectangle.on.rectangle") }
                    .tag(SettingsPage.screens)
                pageContent(.sunshine)
                    .tabItem { Label("Sunshine", systemImage: "arrow.down.circle") }
                    .tag(SettingsPage.sunshine)
                pageContent(.permission)
                    .tabItem { Label("权限", systemImage: "lock.shield") }
                    .tag(SettingsPage.permission)
                pageContent(.diagnostics)
                    .tabItem { Label("诊断", systemImage: "stethoscope") }
                    .tag(SettingsPage.diagnostics)
                pageContent(.about)
                    .tabItem { Label("关于", systemImage: "info.circle") }
                    .tag(SettingsPage.about)
            }
        }
    }

    @ViewBuilder
    private func pageContent(_ page: SettingsPage) -> some View {
        switch page {
        case .general: GeneralPageView(model: model)
        case .screens: ScreensPageView(model: model)
        case .sunshine: SunshinePageView(model: model)
        case .permission: PermissionPageView(model: model)
        case .diagnostics: DiagnosticsPageView(model: model)
        case .about: AboutPageView(model: model)
        }
    }
}

// MARK: - 通用构件（富行 / 分组框，macOS 系统设置分组行式）

/// 富行：图标 + 标题 + 描述小字 + 尾部控件。
struct RichRow<Trailing: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) { trailing }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

/// 分组框：组标题 + 圆角容器（行间 Divider）。
struct SettingsGroupBox<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            VStack(spacing: 0) { content }
                .glassSurface(cornerRadius: 10)
        }
    }
}

// MARK: - 通用页面

struct GeneralPageView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        GlassSurfaceContainer(spacing: 12) {
        VStack(alignment: .leading, spacing: 16) {
            SettingsGroupBox(title: "显示器") {
                RichRow(symbol: "display", title: "保持显示器缩放",
                        detail: "拓扑变化后恢复 host 缩放，防低分辨率闪烁") {
                    Toggle("", isOn: keepBinding).labelsHidden().toggleStyle(.switch)
                        .accessibilityLabel("保持显示器缩放")
                }
            }
            SettingsGroupBox(title: "串流") {
                RichRow(symbol: "speaker.slash", title: "禁用音频串流",
                        detail: "同步写入全部实例 conf（值变才重启该实例）") {
                    Toggle("", isOn: audioBinding).labelsHidden().toggleStyle(.switch)
                        .accessibilityLabel("禁用音频串流")
                }
            }
            SettingsGroupBox(title: "系统") {
                RichRow(symbol: "power", title: "开机自启",
                        detail: "登录时自动启动 MoonRise") {
                    Toggle("", isOn: loginBinding).labelsHidden().toggleStyle(.switch)
                        .accessibilityLabel("开机自启")
                }
                Divider()
                RichRow(symbol: "command", title: "⌘Q 仅关闭设置窗口",
                        detail: "开启后，在设置窗口按 ⌘Q 只关闭窗口；仍可从菜单栏退出 MoonRise") {
                    Toggle("", isOn: closeSettingsOnCommandQBinding).labelsHidden().toggleStyle(.switch)
                        .accessibilityLabel("⌘Q 仅关闭设置窗口")
                }
            }
            SettingsGroupBox(title: "维护") {
                RichRow(symbol: "arrow.triangle.2.circlepath", title: "重启全部实例",
                        detail: "全部屏实例串行重启（串流短暂中断）") {
                    Button("重启") { model.runMaintenance(model.callbacks.restartAllInstances) }
                        .disabled(model.maintenanceBusy)
                }
                Divider()
                RichRow(symbol: "arrow.clockwise", title: "重新同步",
                        detail: "按当前配置重建全部屏幕与实例设置（值变才重启）") {
                    Button("同步") { model.runMaintenance(model.callbacks.resyncAll) }
                        .disabled(model.maintenanceBusy)
                }
                if let status = model.maintenanceMessage {
                    Divider()
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
            }
        }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(ContentSizeReporter { size in model.reportContentSize(size, for: .general) })
        .alert("开机自启设置失败", isPresented: loginAlertBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(model.loginItemAlert ?? "")
        }
    }

    private var keepBinding: Binding<Bool> {
        Binding(
            get: { model.keepHostScaling },
            set: { newValue in
                model.keepHostScaling = newValue
                model.callbacks.setKeepHostScaling?(newValue)
            })
    }

    private var audioBinding: Binding<Bool> {
        Binding(
            get: { model.disableAudioStreaming },
            set: { newValue in
                model.disableAudioStreaming = newValue
                model.callbacks.setDisableAudioStreaming?(newValue)
            })
    }

    private var closeSettingsOnCommandQBinding: Binding<Bool> {
        Binding(
            get: { model.closeSettingsOnCommandQ },
            set: { newValue in
                model.closeSettingsOnCommandQ = newValue
                model.callbacks.setCloseSettingsOnCommandQ?(newValue)
            })
    }

    private var loginBinding: Binding<Bool> {
        Binding(
            get: { model.loginItemEnabled },
            set: { newValue in
                model.loginItemEnabled = newValue
                model.callbacks.setLoginItem?(newValue)
            })
    }

    private var loginAlertBinding: Binding<Bool> {
        Binding(
            get: { model.loginItemAlert != nil },
            set: { if !$0 { model.loginItemAlert = nil } })
    }
}

// MARK: - Sunshine 页面（受管来源：当前版本与更新）

struct SunshinePageView: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.openWindow) private var openWindow
    /// 重置默认 Sunshine 屏幕选择的确认弹窗。
    @State private var showResetDefaultScreenAlert = false
    /// 待确认结束的非受管进程（视图本地交互状态）。
    @State private var pendingTermination: SunshineProcessInfo?

    var body: some View {
        GlassSurfaceContainer(spacing: 12) {
        VStack(alignment: .leading, spacing: 16) {
            statusSection
            versionSection
            // 结果文案紧贴触发点：检查结果与安装结果同处一组下方
            if let message = model.sunshineMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            sunshineInfoSection
            defaultSunshineSection
            strayProcessSection
        }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(ContentSizeReporter { size in model.reportContentSize(size, for: .sunshine) })
        .alert("重置 Sunshine 的默认屏幕？", isPresented: $showResetDefaultScreenAlert) {
            Button("取消", role: .cancel) {}
            Button("重置屏幕选择") { model.callbacks.resetDefaultSunshineScreen?() }
        } message: {
            Text("将移除 \(DefaultSunshineReset.displayPath) 中手动选定的串流屏幕（output_name），其余设置不变。Sunshine 之后自行选择默认屏幕；请勿在 Sunshine Web UI 同时保存配置。")
        }
        .alert("重置 Sunshine 的默认屏幕", isPresented: resetMessageBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(model.resetDefaultScreenMessage ?? "")
        }
    }

    private var resetMessageBinding: Binding<Bool> {
        Binding(
            get: { model.resetDefaultScreenMessage != nil },
            set: { if !$0 { model.resetDefaultScreenMessage = nil } })
    }

    private var statusSection: some View {
        SettingsGroupBox(title: "状态") {
            RichRow(symbol: "checkmark.seal", title: model.sunshineReady ? "就绪" : "未获取",
                    detail: model.sunshineReady
                        ? "受管副本（官方 release 下载并验签，来源路径见下方详细信息）"
                        : "尚未安装受管 Sunshine——点下方「检查」再「安装」后即可使用屏幕功能") {}
        }
    }

    /// 用户默认 Sunshine（MoonRise 不托管）：仅提供屏幕选择重置，不启动/重启/停止它。
    private var defaultSunshineSection: some View {
        SettingsGroupBox(title: "Sunshine 默认实例") {
            RichRow(symbol: "display",
                    title: "重置 Sunshine 的默认屏幕",
                    detail: "移除默认 conf 中手动选定的串流屏幕（output_name），恢复由 Sunshine 自动选择；不影响其他设置、凭据与配对，也不重启 Sunshine") {
                Button("重置…") { showResetDefaultScreenAlert = true }
                    .disabled(model.resetDefaultScreenBusy)
            }
        }
    }

    // MARK: 非受管进程（手动扫描 → 逐进程确认结束）

    private var strayProcessSection: some View {
        SettingsGroupBox(title: "非 MoonRise 管理的 Sunshine 进程") {
            RichRow(symbol: "magnifyingglass",
                    title: "扫描不在 MoonRise 管理下的 Sunshine",
                    detail: "含外部安装的 Sunshine 与上次运行遗留的受管实例；正在运行的受管实例不会列出，结束前需确认") {
                Button(model.strayScanState == .scanning ? "扫描中…" : "扫描") {
                    model.sunshineCallbacks.scanStraySunshine?()
                }
                .disabled(model.strayBusy)
            }
            ForEach(model.strayProcesses) { process in
                StrayProcessRow(process: process, busy: model.strayBusy) { pending in
                    pendingTermination = pending
                }
            }
            if let message = model.strayMessage {
                Divider()
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
        }
        .confirmationDialog(
            "结束该 Sunshine 进程？",
            isPresented: pendingTerminationBinding,
            presenting: pendingTermination
        ) { process in
            Button("结束", role: .destructive) {
                pendingTermination = nil
                model.sunshineCallbacks.terminateStraySunshine?(process.pid)
            }
            Button("取消", role: .cancel) { pendingTermination = nil }
        } message: { process in
            Text("将结束 pid \(String(process.pid))（\(process.kindLabel)）：\n\(process.executablePath)\n\n先发送 SIGTERM，3 秒未退出再强制结束；正在串流的会话会中断。")
        }
    }

    private var pendingTerminationBinding: Binding<Bool> {
        Binding(
            get: { pendingTermination != nil },
            set: { if !$0 { pendingTermination = nil } })
    }

    // MARK: Sunshine 信息（本地安装相关，逐行可复制）

    @State private var infoExpanded = false

    private var versionSection: some View {
        SettingsGroupBox(title: "版本") {
            RichRow(symbol: "tag", title: "当前版本",
                    detail: model.sunshineReady
                        ? "正在使用的受管版本"
                        : "尚未安装，点下方「检查」后安装") {
                Text(model.sunshineInstalledVersion.map { "v" + $0 } ?? "-")
                    .font(.body.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(model.sunshineReady ? .primary : .secondary)
            }
            Divider()
            RichRow(symbol: "square.and.arrow.down", title: "安装与更新",
                    detail: acquireDetail) {
                HStack(spacing: 8) {
                    Button("检查") { model.sunshineCallbacks.checkUpdates?() }
                        .disabled(!model.sunshineCheckEnabled)
                    Button(model.sunshineActionTitle) { openInstallWindow() }
                        .prominentGlassButton()
                        .disabled(!model.sunshineActionEnabled)
                }
            }
        }
    }

    /// 「安装与更新」行说明：随检查结论变化（结论细节由下方结果文案给出）。
    private var acquireDetail: String {
        switch model.sunshineUpdateStatus {
        case .updateAvailable(let installedTag, let latestTag):
            return "当前 \(installedTag)，可安装 \(latestTag)"
        case .upToDate:
            return "已安装的是最新受管版本"
        case .installedAhead(let installedTag, let latestTag):
            return "已安装版本 \(installedTag) 晚于最新发布 \(latestTag)（异常）"
        case .notInstalled:
            return "下载所选版本并安装为受管副本"
        case .none:
            return model.sunshineReady
                ? "点「检查」获取可用版本列表"
                : "检查后选择版本，安装为受管副本"
        }
    }

    /// 打开安装弹窗：非安装进行中时重置安装目标与上次结果。
    private func openInstallWindow() {
        if model.acquirePhase == nil {
            model.selectedVersion = model.releases.first?.tag ?? ""
            model.acquireMessage = nil
            model.sunshineAcquireSucceeded = false
        }
        openWindow(id: MoonRiseScene.sunshineInstall)
    }

    private var sunshineInfoSection: some View {
        SettingsGroupBox(title: "Sunshine 信息") {
            VStack(spacing: 0) {
                // 整行 Button：点击区覆盖「详细信息」文字、中间空隙与折叠箭头本体
                // （DisclosureGroup 系统箭头渲染在 label 边界外，点不到）
                Button {
                    withAnimation { infoExpanded.toggle() }
                } label: {
                    HStack {
                        Text("详细信息")
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(infoExpanded ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                if infoExpanded {
                    VStack(alignment: .leading, spacing: 6) {
                    infoRow("受管 bundle", Paths.managedSunshineBundleURL.path)
                    infoRow("可执行文件", Paths.managedSunshineExecutableURL.path)
                    infoRow("本机架构", ManagedSunshineStore.archAssetName)
                    ForEach(model.summaries.sorted { $0.slotNumber < $1.slotNumber }) { summary in
                        Text(summary.name)
                            .font(.callout).fontWeight(.semibold)
                            .foregroundStyle(.tint)
                            .padding(.top, 6)
                        infoRow("conf", InstanceConf.confURL(for: summary.slotID).path)
                        infoRow("日志", InstanceConf.logURL(for: summary.slotID).path)
                        if let port = summary.port {
                            infoRow("端口族", "\(port)（配对）· \(port + 1)（Web UI）· \(port + 21)（RTSP）")
                        } else {
                            infoRow("端口族", "未分配")
                        }
                        infoRow("output_name", summary.displayID.map(String.init) ?? "（无）")
                    }
                }
                .padding(.vertical, 6)
                }
            }
            .font(.callout)
            .padding(.horizontal, 4)
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            Text(value)
                .font(.footnote.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(value, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("复制")
        }
    }

}
extension SunshineProcessInfo {
    /// 界面用类别名。
    var kindLabel: String {
        switch kind {
        case .external: return "外部 Sunshine"
        case .orphanedManaged: return "MoonRise 遗留实例"
        }
    }
}

/// 单个非受管 Sunshine 进程行（只读数据 + 结束回调；确认由父视图负责）。
struct StrayProcessRow: View {
    let process: SunshineProcessInfo
    let busy: Bool
    let onTerminate: (SunshineProcessInfo) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            RichRow(symbol: process.kind == .orphanedManaged ? "exclamationmark.arrow.circlepath" : "shippingbox",
                    title: "pid \(process.pid) · \(process.kindLabel)",
                    detail: displayedPath) {
                Button("结束") { onTerminate(process) }
                    .disabled(busy)
                    .accessibilityLabel(Text("结束 pid " + String(process.pid)))
            }
        }
    }

    /// 单行展示：家目录缩写 + 过长中间截断（完整路径在确认框里给出）。
    private var displayedPath: String {
        let shortened = process.executablePath.replacingOccurrences(
            of: NSHomeDirectory(), with: "~")
        guard shortened.count > processPathDisplayLimit else { return shortened }
        let head = shortened.prefix(processPathHeadLength)
        let tail = shortened.suffix(processPathTailLength)
        return "\(head)…\(tail)"
    }

    private let processPathDisplayLimit = 76
    private let processPathHeadLength = 32
    private let processPathTailLength = 40
}

// MARK: - 屏幕页面

struct ScreensPageView: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        content
            .overlay {
                if !model.sunshineReady {
                    // 锁定态：无 Sunshine 无屏——遮罩说明并引导 Sunshine 页
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
                        VStack(spacing: 12) {
                            Label("Sunshine 未就绪，屏幕功能暂不可用", systemImage: "arrow.down.circle")
                                .font(.callout.weight(.medium))
                            Button("打开 Sunshine 页") {
                                model.page = .sunshine
                            }
                            .prominentGlassButton()
                        }
                        .padding(24)
                        .glassSurface(cornerRadius: 16)
                    }
                }
            }
    }

    private var content: some View {
        GlassSurfaceContainer(spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                ipSection
                let sorted = model.displays.sorted { $0.slotNumber < $1.slotNumber }
                if sorted.isEmpty {
                    emptyState
                }
                ForEach(sorted) { display in
                    ScreenCard(
                        display: display,
                        summary: model.summary(for: display.id),
                        error: model.errors[display.id],
                        canDelete: sorted.count > 1,
                        callbacks: model.callbacks,
                        openWindow: openWindow)
                        .disabled(!model.sunshineReady)
                }
                HStack {
                    Button("打开系统设置 · 显示器") {
                        model.callbacks.openDisplaySystemSettings?()
                    }
                    Spacer()
                    Button("添加屏幕…") {
                        openWindow(id: "moonrise.add")
                    }
                    .prominentGlassButton()
                    .disabled(!model.sunshineReady)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Retina 指引（公共信息）")
                        .font(.callout.weight(.semibold))
                    Text("Retina 清晰度取决于两项设置：")
                    Text("① 系统设置 → 显示器：选中 Moon 屏，按该屏「修改…」窗口给出的应选值设置分辨率（HiDPI 开启时选「看起来像」逻辑尺寸）")
                    Text("② Moon 端 Moonlight：分辨率设为与该屏像素尺寸一致、全屏显示")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .glassSurface(cornerRadius: 10)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(ContentSizeReporter { size in model.reportContentSize(size, for: .screens) })
    }

    /// 公共信息：本机全部有效 IPv4（多屏共用，只展示）。
    private var ipSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("本机 IP 地址 · 多屏共用")
                .font(.subheadline).fontWeight(.semibold)
                .foregroundStyle(.secondary)
            // 自适应网格换行：任意数量 IP 不溢出（虚拟桥/多网卡场景；SwiftUI Flow 无 macOS 版）
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 115), spacing: 8)],
                alignment: .leading,
                spacing: 6
            ) {
                ForEach(model.lanAddresses, id: \.self) { ip in
                    Text(ip)
                        .font(.system(.caption, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 2)
                        .glassCapsule(fallbackFill: Color(nsColor: .controlBackgroundColor))
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text("还没有扩展屏幕")
                .font(.headline)
            Text("点下方「添加屏幕…」创建第一块屏：可选 MacBook / iPad 等预设，或自定义规格。创建后在 Moonlight 手动添加对应的 IP:端口 即可连接。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

/// 单屏卡片：状态胶囊 + 信息行 + 行内控件 + 错误行。
private struct ScreenCard: View {
    let display: DisplayConfig
    let summary: AppController.ScreenSummary?
    let error: String?
    /// 最后一块屏不可删除（全停用即可）。
    let canDelete: Bool
    let callbacks: ScreenCallbacks
    let openWindow: OpenWindowAction

    /// 删除确认对话的挂载标记（item-based：presenting 传回该屏）。
    @State private var slotToDelete: DisplayConfig?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            HStack(spacing: 8) {
                Text(specText)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                if display.spec.modeSpecs.count > 1 {
                    // 等效分辨率徽章：仅在有逻辑模式时显示，值取声明的逻辑尺寸
                    Text("等效 \(display.spec.logicalWidth)×\(display.spec.logicalHeight)")
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.tint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.tint.opacity(0.12)))
                }
            }
            actionRow
            if let error {
                Text("✗ \(error)")
                    .font(.caption)
                    .foregroundColor(.red)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: 10)
        .opacity(display.enabled ? 1 : 0.62)
        .confirmationDialog(
            "删除「\(display.name)」？",
            isPresented: Binding(
                get: { slotToDelete != nil },
                set: { if !$0 { slotToDelete = nil } }),
            titleVisibility: .visible,
            presenting: slotToDelete
        ) { slot in
            Button("删除（销屏并清理）", role: .destructive) { callbacks.deleteSlot?(slot) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("将销毁该虚拟屏并删除实例数据（编号留洞不重排）；Moonlight 端旧主机条目会失效。")
        }
    }

    private var header: some View {
        HStack {
            statePill
            Text(display.name).fontWeight(.semibold)
            // String 显式转换：插值走本地化格式会给 5 位端口加千分位（D11 无千分位）
            // 端口徽章：客户端手动添加主机需要 IP:端口，突出显示
            Text(portBadgeText)
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(.tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Capsule().fill(.tint.opacity(0.12)))
            Spacer()
            Text(summary?.syncStatus ?? "")
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(.secondary)
        }
    }

    /// 端口徽章文本（未分配 = 端口耗尽等迁移残留，不可连接）。
    private var portBadgeText: String {
        guard let port = display.sunshinePort else { return "端口未分配" }
        return "端口 \(String(port))"
    }

    /// 规格行：宽×高 · 刷新率 Hz · HiDPI（等效分辨率独立徽章突出显示）。
    private var specText: String {
        var parts = ["\(display.width)×\(display.height)", "\(display.refreshRate) Hz"]
        if display.hiDPI {
            parts.append("HiDPI")
        }
        return parts.joined(separator: " · ")
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            Toggle("启用", isOn: enabledBinding)
                .toggleStyle(.switch)
                .font(.caption)
                .accessibilityLabel("启用 \(display.name)")
            Button("配对…") { openWindow(id: "moonrise.pairing", value: display.id) }
                .disabled(!display.enabled || display.sunshinePort == nil)
            Button("修改…") { openWindow(id: "moonrise.edit", value: display.id) }
            Menu {
                Button("重启串流") { callbacks.restartSlot?(display.id) }
                Button("Web UI") { callbacks.openWebUI?(display.sunshinePort! + 1) }
                    .disabled(display.sunshinePort == nil)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .help("更多操作")
            .disabled(!display.enabled)
            Spacer(minLength: 8)
            Button("删除（销屏并清理）") { slotToDelete = display }
                .foregroundColor(.red)
                .disabled(!canDelete)
        }
        .font(.caption)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { display.enabled },
            set: { newValue in
                guard newValue != display.enabled else { return }
                var updated = display
                updated.enabled = newValue
                callbacks.toggleEnabled?(updated, false)
            })
    }

    /// 状态胶囊（四态）。
    @ViewBuilder
    private var statePill: some View {
        let state = summary?.state ?? (display.enabled ? ScreenState.offline : .disabled)
        let base = Text(state.label)
            .font(.caption)
            .fontWeight(.semibold)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
        switch state {
        case .streaming:
            base.background(Capsule().fill(Color.green)).foregroundColor(.white)
        case .offline:
            base.background(Capsule().fill(Color.orange)).foregroundColor(.white)
        case .idle:
            base.overlay(Capsule().stroke(.secondary, lineWidth: 1)).foregroundStyle(.secondary)
        case .disabled:
            base.overlay(Capsule().stroke(.secondary, style: StrokeStyle(lineWidth: 1, dash: [3]))).foregroundStyle(.secondary)
        }
    }
}

// MARK: - 诊断页面

struct DiagnosticsPageView: View {
    @ObservedObject var model: SettingsModel
    @State private var loading = true
    @State private var sections: [DiagnosticsModel.CheckSection] = []
    /// 结果容器实测高度（滚动区按它收紧或钳制滚动）。
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if sections.isEmpty && loading {
                // 首次进入（无旧结果）的占位
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在检查…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 40)
            } else {
                // 结果区：内容实测高度 ≤ 钳制值时按内容收紧；超出则在窗内滚动
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(sections) { section in
                            Text(section.header ?? "公共检查")
                                .font(.subheadline).fontWeight(.semibold)
                                .foregroundStyle(.tint)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 8)
                                .background(.tint.opacity(0.06))
                            ForEach(section.rows.indices, id: \.self) { index in
                                RichRow(symbol: section.rows[index].symbol,
                                        title: section.rows[index].title,
                                        detail: section.rows[index].detail) {
                                    Text(section.rows[index].status.badge).font(.caption)
                                }
                                if index < section.rows.count - 1 {
                                    Divider()
                                }
                            }
                            Divider()
                        }
                    }
                    .glassSurface(cornerRadius: 10)
                    .modifier(ContentSizeReporter { size in contentHeight = size.height })
                }
                .frame(height: scrollHeight)
            }
            HStack {
                Spacer()
                Button { reload() } label: {
                    HStack(spacing: 6) {
                        if loading {
                            ProgressView().controlSize(.small)
                        }
                        Text("重新检查")
                    }
                }
                .disabled(loading)
                Spacer()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ContentSizeReporter { size in model.reportContentSize(size, for: .diagnostics) })
        .task { reload() }
    }

    /// 滚动区高度：按内容实测值收紧，超出主屏可用余量时钳制并滚动。
    private var scrollHeight: CGFloat? {
        guard contentHeight > 0 else { return nil }
        return min(contentHeight, max(200, primaryVisibleFrame().height - 190))
    }

    /// 切入即检查 / 手动重跑（后台执行，主线程回调）。
    private func reload() {
        guard let provider = model.diagnosticsProvider else { return }
        loading = true
        provider { result in
            sections = result
            loading = false
        }
    }
}

// MARK: - 权限页面

struct PermissionPageView: View {
    @ObservedObject var model: SettingsModel
    private var snapshot: PermissionStatusSnapshot { model.permissionSnapshot }

    var body: some View {
        GlassSurfaceContainer(spacing: 12) {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                RichRow(symbol: "lock.shield",
                        title: "屏幕捕获（MoonRise）",
                        detail: snapshot.captureGranted
                            ? "已授予（全部实例共用该归属）"
                            : "未授予——允许系统弹窗，或在系统设置打开 MoonRise 开关") {
                    if !snapshot.captureGranted {
                        Button("请求屏幕捕获授权") { model.callbacks.requestCapturePermission?() }
                        Button("打开系统设置") { model.callbacks.openCaptureSystemSettings?() }
                    }
                }
                Divider()
                RichRow(symbol: "keyboard",
                        title: "输入控制（MoonRise）",
                        detail: snapshot.inputGranted
                            ? "已授予"
                            : "未授予——Moon 端键鼠控制需要；系统设置打开 MoonRise 开关") {
                    if !snapshot.inputGranted {
                        Button("请求输入控制授权") { model.callbacks.requestInputControlPermission?() }
                        Button("打开系统设置") { model.callbacks.openCaptureSystemSettings?() }
                    }
                }
            }
            .glassSurface(cornerRadius: 10)

            VStack(alignment: .leading, spacing: 2) {
                ForEach(guidanceLines, id: \.self) { line in
                    Text(line)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(ContentSizeReporter { size in model.reportContentSize(size, for: .permission) })
        .onAppear { model.startPermissionPolling() }
        .onDisappear { model.stopPermissionPolling() }
    }

    private var guidanceLines: [String] {
        if !snapshot.captureGranted || !snapshot.inputGranted {
            var lines = ["权限对象是 MoonRise（Sunshine 以子进程运行，macOS 按责任进程向 MoonRise 收权限；给 sunshine 二进制授权无效）。"]
            if !snapshot.captureGranted {
                lines.append("① 屏幕捕获：点「请求屏幕捕获授权」→ 弹窗点「允许」。")
            }
            if !snapshot.inputGranted {
                lines.append("② 输入控制：点「请求输入控制授权」→ 系统设置中打开 MoonRise 开关（Moon 端键鼠控制需要）。")
            }
            lines.append("完成后本页数秒内自动变绿，Sunshine 会自动重启。")
            return lines
        }
        return ["权限就绪 ✓。Sunshine 进程与编码器探测状态见「Sunshine」页。"]
    }
}

// MARK: - 关于页面（应用身份 / 版本 / 简介 / 链接 / 第三方致谢）

struct AboutPageView: View {
    @ObservedObject var model: SettingsModel

    private static let repoURL = URL(string: "https://github.com/rexzhang/moonrise")!
    private static let releasesURL = URL(string: "https://github.com/rexzhang/moonrise/releases")!
    private static let licenseURL = URL(string: "https://mozilla.org/MPL/2.0/")!

    var body: some View {
        GlassSurfaceContainer(spacing: 12) {
        VStack(alignment: .leading, spacing: 16) {
            header

            SettingsGroupBox(title: "项目") {
                Text("MoonRise 创建 HiDPI 虚拟扩展屏（Moon 1…Moon N），每块屏绑定一个 MoonRise 托管的独立 Sunshine 实例；Moonlight 客户端分别连接各屏端口，多台客户端可同时各连一块屏。退出 MoonRise 即销毁全部虚拟屏并停止实例。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }

            SettingsGroupBox(title: "链接") {
                RichRow(symbol: "chevron.left.forwardslash.chevron.right",
                        title: "源代码仓库",
                        detail: "源码、开发文档与问题反馈") {
                    Link("github.com/rexzhang/moonrise", destination: Self.repoURL)
                        .font(.callout)
                }
                Divider()
                RichRow(symbol: "tag", title: "版本发布",
                        detail: "更新日志与安装包") {
                    Link("github.com/rexzhang/moonrise/releases", destination: Self.releasesURL)
                        .font(.callout)
                }
                Divider()
                RichRow(symbol: "doc.text", title: "开源许可证",
                        detail: "Mozilla Public License 2.0") {
                    Link("mozilla.org/MPL/2.0", destination: Self.licenseURL)
                        .font(.callout)
                }
            }

            SettingsGroupBox(title: "第三方致谢") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sunshine：串流组件来自 LizardByte 官方发行（安装时验签 TeamID，最低支持版本 v2026.1112）。")
                    Text("CGVirtualDisplay：虚拟屏基于 macOS 私有 API 的本地薄封装（Objective-C 手动引用计数）。")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
        }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(ContentSizeReporter { size in model.reportContentSize(size, for: .about) })
    }

    private var header: some View {
        HStack(spacing: 16) {
            if let icon = Self.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 72, height: 72)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("MoonRise")
                    .font(.title2.weight(.semibold))
                Text("版本 \(Self.appVersion)（构建 \(Self.appBuild)）")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("将任意支持 Moonlight 的设备变成 Mac 的扩展屏，包括但不限于 iPad/iPhone/Mac，支持 HiDPI")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: 应用身份（按 bundle 资源名读取；调试运行无 .app 外壳时取不到图标属预期）

    @MainActor
    private static var appIcon: NSImage? {
        let iconName = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String
        if let iconName {
            if let image = NSImage(named: iconName) { return image }
            if let url = Bundle.main.url(forResource: iconName, withExtension: "icns"),
               let image = NSImage(contentsOf: url) { return image }
        }
        return NSImage(named: NSImage.applicationIconName)
    }

    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
    }

    private static var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
    }
}
