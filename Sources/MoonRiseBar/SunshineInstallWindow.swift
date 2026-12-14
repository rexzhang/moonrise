// SunshineInstallWindow.swift — 安装/更新受管 Sunshine 的独立窗口：
// 版本选择、最低版本提示、下载进度与安装结果都在此完成（设置页只留入口）。

import AppKit
import MoonRiseCore
import SwiftUI

/// 场景标识（设置页与根视图共用）。
enum MoonRiseScene {
    static let sunshineInstall = "moonrise.sunshineInstall"
}

extension ManagedSunshineStore.Phase {
    /// 阶段显示名（进度区标题）。
    var label: String {
        switch self {
        case .fetching: return "查询版本"
        case .downloading: return "下载中"
        case .extracting: return "提取"
        case .verifying: return "验签"
        case .swapping: return "换装（实例重启）"
        }
    }
}

/// 安装弹窗根视图：状态全部来自 SettingsModel，安装任务由 AppController 持有，关闭窗口不中断。
struct SunshineInstallWindowRootView: View {
    @ObservedObject private var model = SettingsCoordinator.shared.model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("受管 Sunshine 来自官方 GitHub Release，下载后验签再安装；安装期间实例串行重启，串流短暂中断。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("版本", selection: versionBinding) {
                ForEach(model.releases) { release in
                    Text(release.tag).tag(release.tag)
                }
            }
            .frame(width: 260)
            .disabled(model.acquirePhase != nil)

            Text("支持的最低版本 \(ManagedSunshineStore.minimumSupportedVersion)；列表只含达到该版本且提供本机架构安装包的版本。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            progressArea
                .frame(height: 40, alignment: .topLeading)

            if let message = model.acquireMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(model.sunshineAcquireSucceeded ? .secondary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("取消") { dismiss() }
                    .disabled(model.acquirePhase != nil)
                    .opacity(model.sunshineAcquireSucceeded ? 0 : 1)
                    .frame(width: 60)
                Button(primaryTitle) { primaryAction() }
                    .keyboardShortcut(.return)
                    .prominentGlassButton()
                    .disabled(!primaryEnabled)
                    .frame(minWidth: 120)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(16)
        .frame(width: 480)
        .navigationTitle(model.sunshineReady ? "更新 Sunshine" : "安装 Sunshine")
        .onAppear { anchorSelectionIfNeeded() }
        .background(SceneWindowProbe(role: .install))
    }

    // MARK: - 进度区（固定占位，窗口尺寸中途不变）

    @ViewBuilder
    private var progressArea: some View {
        if let phase = model.acquirePhase {
            VStack(alignment: .leading, spacing: 6) {
                Text("进度 · \(phase.label)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if phase == .downloading, model.acquireTotal > 0 {
                    ProgressView(value: Double(model.acquireDone), total: Double(model.acquireTotal))
                    Text("\(model.acquireDone / 1_048_576) / \(model.acquireTotal / 1_048_576) MB")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        } else if model.releases.isEmpty {
            Text(model.sunshineChecking ? "正在获取可用版本…" : "可用版本列表为空——请先在设置 → Sunshine 页点「检查」。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 按钮与选择

    private var primaryTitle: String {
        if model.sunshineAcquireSucceeded { return "完成" }
        if model.acquirePhase != nil { return "安装中…" }
        let base = ManagedSunshineStore.actionTitle(
            status: model.sunshineUpdateStatus, isInstalled: model.sunshineReady, isAcquiring: false)
        return model.selectedVersion.isEmpty ? base : "\(base) \(model.selectedVersion)"
    }

    private var primaryEnabled: Bool {
        if model.sunshineAcquireSucceeded { return true }
        guard model.acquirePhase == nil, !model.sunshineChecking else { return false }
        return model.releases.contains { $0.tag == model.selectedVersion }
    }

    private func primaryAction() {
        if model.sunshineAcquireSucceeded {
            dismiss()
            return
        }
        model.sunshineCallbacks.acquire?(model.selectedVersion)
    }

    /// 下拉改选版本即清除上次安装结果，可在同一窗口内继续安装。
    private var versionBinding: Binding<String> {
        Binding(
            get: { model.selectedVersion },
            set: { newValue in
                model.selectedVersion = newValue
                model.acquireMessage = nil
                model.sunshineAcquireSucceeded = false
            })
    }

    private func anchorSelectionIfNeeded() {
        guard model.acquirePhase == nil else { return }
        if !model.releases.contains(where: { $0.tag == model.selectedVersion }) {
            model.selectedVersion = model.releases.first?.tag ?? ""
        }
    }
}
