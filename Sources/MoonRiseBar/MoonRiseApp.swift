// MoonRiseApp.swift — @main SwiftUI 入口：MenuBarExtra(.menu) 标准菜单（菜单栏）+
// Settings 场景（设置窗口）+ WindowGroup / Window 场景（修改 / 配对 / 添加子窗口）。

import SwiftUI
import AppKit
import MoonRiseCore

/// 菜单面板可观察状态：AppController 经 syncPanel 主线程推送（真源在 AppController）。
@MainActor
final class PanelModel: ObservableObject {
    static let shared = PanelModel()
    @Published var phase: AppController.Phase = .starting
    @Published var summaries: [AppController.ScreenSummary] = []
    @Published var busy = false

    private init() {}
}

@main
struct MoonRiseApp: App {
    @NSApplicationDelegateAdaptor(AppController.self) private var appDelegate
    @StateObject private var panel = PanelModel.shared

    var body: some Scene {
        MenuBarExtra {
            menuContent
        } label: {
            switch panel.phase {
            case .starting, .running:
                Image(nsImage: BrandGlyph.normal())
            case .locked, .degraded:
                Image(nsImage: BrandGlyph.problem())
            }
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsRootView(model: SettingsCoordinator.shared.model)
                .tint(Color.moonriseAccent)
        }

        WindowGroup("修改屏幕", id: "moonrise.edit", for: UUID.self) { $slotID in
            EditWindowRootView(slotID: $slotID)
                .tint(Color.moonriseAccent)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        WindowGroup("配对", id: "moonrise.pairing", for: UUID.self) { $slotID in
            PairingWindowRootView(slotID: $slotID)
                .tint(Color.moonriseAccent)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("添加屏幕", id: "moonrise.add") {
            AddWindowRootView()
                .tint(Color.moonriseAccent)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("安装 Sunshine", id: MoonRiseScene.sunshineInstall) {
            SunshineInstallWindowRootView()
                .tint(Color.moonriseAccent)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }

    // MARK: - 菜单项（标准菜单）

    @ViewBuilder
    private var menuContent: some View {
        switch panel.phase {
        case .starting:
            Text("启动中…")
        case .locked:
            SettingsMenuButton(title: "Sunshine 未就绪 — 点击设置", page: .sunshine)
        case .running:
            Text(aggregateText)
        case .degraded(let message):
            Text("错误：\(message)")
        }
        Divider()
        ForEach(panel.summaries) { summary in
            Button {
                appDelegate.toggleScreen(slotID: summary.slotID)
            } label: {
                Label(title: { Text("\(summary.name) · \(summary.state.label)") },
                      icon: { Image(nsImage: BrandGlyph.dot(for: summary.state)) })
            }
            .disabled(panel.busy || panel.phase == .locked)
        }
        Divider()
        SettingsMenuButton(title: "设置…", systemImage: "gearshape")
        Divider()
        SettingsMenuButton(title: "关于 MoonRise", page: .about)
        Divider()
        Button("退出") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }

    private var aggregateText: String {
        let summaries = panel.summaries
        let enabledCount = summaries.filter(\.enabled).count
        let streamingCount = summaries.filter { $0.state == .streaming }.count
        let instancesTotal = summaries.filter { $0.enabled }.count
        let instancesRunning = summaries.filter { $0.enabled && $0.instanceRunning }.count
        return "\(enabledCount) 屏 · 串流 \(streamingCount) · 实例 \(instancesRunning)/\(instancesTotal)"
    }
}

/// 菜单项：打开设置窗口并直达指定页。
/// 打开动作走 SwiftUI `openSettings`（macOS 14+ 场景动作）——菜单跟踪期间
/// `NSApp.sendAction(showSettingsWindow:)` 会派发成功却不真正开窗。
/// 菜单项：统一走 SettingsCoordinator 的打开/唤起请求；需要新开场景时才调用 openSettings。
private struct SettingsMenuButton: View {
    let title: String
    var page: SettingsPage?
    var systemImage: String?
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button {
            if !SettingsCoordinator.shared.beginOpenSettings(page: page) {
                openSettings()
            }
        } label: {
            if let systemImage {
                Label(title, systemImage: systemImage)
            } else {
                Text(title)
            }
        }
    }
}

// MARK: - 修改窗口（按屏）

struct EditWindowRootView: View {
    @Binding var slotID: UUID?
    @ObservedObject private var model = SettingsCoordinator.shared.model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let slotID, let display = model.displays.first(where: { $0.id == slotID }) {
                ScreenEditView(
                    mode: .edit(display),
                    streaming: model.summary(for: display.id)?.state == .streaming,
                    others: model.displays.filter { $0.id != display.id },
                    onApply: { candidate, reportError in
                        model.callbacks.applyEdit?(candidate) { errorMessage in
                            if let errorMessage {
                                reportError(errorMessage)
                            } else {
                                dismiss()
                            }
                        }
                    },
                    onClose: { dismiss() })
                    .navigationTitle("修改屏幕 — \(display.name)")
                    .onChange(of: model.displays.map(\.id)) { _, ids in
                        // 屏幕被删除：编辑窗口随之关闭（原 closeEdit 语义）
                        if !ids.contains(slotID) { dismiss() }
                    }
            } else {
                VStack(spacing: 10) {
                    Text("该屏幕不存在或已被删除")
                        .foregroundStyle(.secondary)
                    Button("关闭") { dismiss() }
                }
                .padding(20)
                .frame(width: 280)
            }
        }
        .background(SceneWindowProbe(role: .edit(slotID)))
    }
}

// MARK: - 配对窗口（按屏）

struct PairingWindowRootView: View {
    @Binding var slotID: UUID?
    @ObservedObject private var model = SettingsCoordinator.shared.model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let slotID, let display = model.displays.first(where: { $0.id == slotID }) {
                if let port = display.sunshinePort {
                    PairingView(
                        slotID: display.id,
                        screenName: display.name,
                        webPort: InstanceWebAPI.webPort(base: port),
                        port: port,
                        lanAddresses: model.lanAddresses,
                        certURL: InstanceConf.credentialsDirectory(for: display.id)
                            .appendingPathComponent("cacert.pem"),
                        credentialsURL: InstanceWebAPI.webUICredentialsURL(for: display.id),
                        onClose: { dismiss() })
                        .navigationTitle("配对 — \(display.name)")
                } else {
                    VStack(spacing: 10) {
                        Text("该屏尚未分配实例端口（暂不可配对）")
                            .foregroundStyle(.secondary)
                        Button("关闭") { dismiss() }
                    }
                    .padding(20)
                    .frame(width: 280)
                }
            } else {
                VStack(spacing: 10) {
                    Text("该屏幕不存在或已被删除")
                        .foregroundStyle(.secondary)
                    Button("关闭") { dismiss() }
                }
                .padding(20)
                .frame(width: 280)
            }
        }
        .background(SceneWindowProbe(role: .pairing(slotID)))
    }
}

// MARK: - 添加窗口（单例）

struct AddWindowRootView: View {
    @ObservedObject private var model = SettingsCoordinator.shared.model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScreenEditView(
            mode: .add(initialName: AppController.nextAutoName(used: Set(model.displays.map(\.name)))),
            streaming: false,
            others: model.displays,
            onApply: { candidate, reportError in
                model.callbacks.applyAdd?(candidate) { errorMessage in
                    if let errorMessage {
                        reportError(errorMessage)
                    } else {
                        dismiss()
                    }
                }
            },
            onClose: { dismiss() })
            .navigationTitle("添加屏幕")
            .background(SceneWindowProbe(role: .add))
    }
}
