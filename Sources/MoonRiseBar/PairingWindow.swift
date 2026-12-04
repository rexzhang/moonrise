// PairingWindow.swift — 配对窗口（W3，SwiftUI）：凭据预置 → 轮询待配对设备 → PIN 提交。
// 凭据为空即自动预置接管；已自设凭据时降级为 Web UI 引导（凭据归用户）。
// 传输：InstanceWebConnection 以槽内受管证书 pin 服务端，不匹配不发送任何请求。

import AppKit
import SwiftUI
import MoonRiseCore

@MainActor
final class PairingModel: ObservableObject {
    enum Phase: Equatable {
        case provisioning
        case fallback(String)   // 凭据预置失败（用户已自设 / 超时离线 / 端口身份不符）
        case running
    }

    @Published var phase: Phase = .provisioning
    @Published var devices: [InstanceWebAPI.PendingPairing] = []
    @Published var selectedDeviceID: String?
    @Published var pin: String = ""
    @Published var result: (text: String, ok: Bool)?
    /// 本轮配对已成功（停轮询，界面只显示成功态）。
    @Published var pairedDone = false
    /// PIN 提交进行中（按钮禁用 + spinner，防重复提交）。
    @Published var submitting = false
    @Published var credentials: InstanceWebAPI.Credentials?

    private var connection: InstanceWebAPI.Connection?
    private var pollTask: Task<Void, Never>?

    /// 启动配对：先尝试自动预置凭据（凭据为空即接管，一站式配对）；
    /// 已自设凭据、实例未就绪或端口身份不符时降级为 Web UI 引导。
    func start(webPort: Int, certURL: URL?, credentialsURL: URL) {
        let connection = InstanceWebAPI.Connection(certURL: certURL, webPort: webPort)
        Task {
            if let credentials = await InstanceWebAPI.provisionCredentialsIfNeeded(connection: connection, credentialsURL: credentialsURL) {
                self.credentials = credentials
                self.connection = connection
                phase = .running
                pollTask = Task { [weak self] in
                    while !Task.isCancelled {
                        await self?.poll()
                        try? await Task.sleep(for: .seconds(2))
                    }
                }
                return
            }
            phase = .fallback(await Self.fallbackMessage(connection: connection))
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// 预置失败后的原因细分：预置超时（最长 12 秒）后单次探测，
    /// 区分已自设凭据 / 证书缺失 / 实例不可达 / 预置未完成。
    private static func fallbackMessage(connection: InstanceWebAPI.Connection) async -> String {
        let probe = await InstanceWebAPI.probeWebUI(connection: connection)
        if probe == .configured {
            return "该实例已设置 Web UI 凭据，请到 Web UI 配对"
        }
        if !connection.isPinned {
            return "无法确认端口身份（证书缺失）——已停止自动配对"
        }
        switch probe {
        case .offline:
            return "实例未运行或不可达——请先在屏幕管理页启用/重启该屏，再重开配对窗口"
        case .empty:
            return "实例 Web 凭据预置未完成，请重开配对窗口重试"
        case .configured:
            return "该实例已设置 Web UI 凭据，请到 Web UI 配对"
        }
    }

    func poll() async {
        guard let connection else { return }
        do {
            let newDevices = try await InstanceWebAPI.pendingPairings(connection: connection, credentials: credentials)
            if newDevices.map(\.id) != devices.map(\.id) {
                Log.info("配对轮询：待配对设备 \(newDevices.map(\.name))")
            }
            devices = newDevices
            if selectedDeviceID == nil {
                selectedDeviceID = newDevices.first?.id
            }
        } catch {
            // 轮询错误就地显示，继续轮询（D12 对账原则）
            Log.error("配对轮询失败：\(error.localizedDescription)")
            result = ("✗ \(error.localizedDescription)", false)
        }
    }

    func submit() {
        guard let connection, !submitting else { return }
        guard let device = devices.first(where: { $0.id == selectedDeviceID }) else { return }
        guard let credentials else {
            result = ("✗ 实例 Web 凭据未预置", false)
            return
        }
        let pairingID = device.id
        let deviceName = device.name
        Log.info("配对提交：设备=\(deviceName) pairing_id=\(pairingID) pin=\(pin)")
        submitting = true
        Task {
            defer { submitting = false }
            do {
                let paired = try await InstanceWebAPI.submitPin(
                    connection: connection,
                    credentials: credentials,
                    pairingID: pairingID,
                    name: deviceName,
                    pin: pin)
                if paired {
                    Log.info("配对成功：设备=\(deviceName)")
                    pairedDone = true
                    result = ("✓ 已配对，客户端可连接", true)
                    pin = ""
                    devices = []
                    selectedDeviceID = nil
                    pollTask?.cancel()
                    pollTask = nil
                } else {
                    Log.error("配对被拒：PIN 错误或验证失败，清理残留会话 \(pairingID)")
                    result = ("✗ 配对失败：PIN 错误或验证失败（客户端重新发起后可再试）", false)
                    // 清理残留会话（失败后服务端可能仍挂着重试会话）
                    try? await InstanceWebAPI.cancelPairing(connection: connection, credentials: credentials, pairingID: pairingID)
                }
            } catch {
                Log.error("配对提交异常：\(error.localizedDescription)")
                result = ("✗ \(error.localizedDescription)", false)
                // 异常路径也可能留下半完成的会话，一并清理
                try? await InstanceWebAPI.cancelPairing(connection: connection, credentials: credentials, pairingID: pairingID)
            }
        }
    }
}

struct PairingView: View {
    let slotID: UUID
    let screenName: String
    let webPort: Int
    /// 实例 base 端口（Moonlight 手动添加主机的端口号）。
    let port: Int
    /// 本机全部有效 IPv4（与端口逐行组成主机地址，供 Moonlight 添加用）。
    let lanAddresses: [String]
    /// 槽内受管证书（credentials/cacert.pem）：pin 服务端身份。
    let certURL: URL
    /// MoonRise 侧凭据副本路径（实例 credentials/webui.json）。
    let credentialsURL: URL
    let onClose: () -> Void

    @StateObject private var model = PairingModel()
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.phase {
            case .provisioning:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("准备中…")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .fallback(let message):
                Text("⚠ \(message)")
                    .font(.callout)
                Text("1. 打开 \(webUIText)\n2. 登录后在「PIN」页输入客户端显示的 PIN")
                    .font(.callout)
                    .textSelection(.enabled)
                Button("打开 Web UI") {
                    if let url = URL(string: "https://localhost:\(webPort)") {
                        openURL(url)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
            case .running:
                if model.pairedDone {
                    // 成功态只显示结果行，不再展示等待/待配对区域
                } else if model.devices.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("等待客户端发起配对…（在 Moonlight 上选择本主机并连接，客户端会显示 4 位 PIN）")
                            .font(.callout)
                    }
                } else {
                    Text("待配对设备").font(.callout).fontWeight(.semibold)
                    ForEach(model.devices, id: \.id) { device in
                        HStack {
                            Image(systemName: model.selectedDeviceID == device.id ? "record.circle" : "circle")
                            Text("\(device.name)（\(device.address)）")
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { model.selectedDeviceID = device.id }
                    }
                    HStack {
                        Text("PIN").font(.callout)
                        TextField("4 位数字", text: $model.pin)
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 100)
                        if model.submitting {
                            ProgressView().controlSize(.small)
                        }
                        Button("提交配对") { model.submit() }
                            .disabled(!InstanceWebAPI.isValidPin(model.pin) || model.selectedDeviceID == nil || model.submitting)
                    }
                }
                if let result = model.result {
                    Text(result.text)
                        .font(.callout)
                        .foregroundColor(result.ok ? .green : .red)
                }
                credentialsSection
            }
            hostAddressesSection
            HStack {
                Spacer()
                Button("关闭") { onClose() }
            }
        }
        .padding(16)
        .frame(width: 350, alignment: .leading)
        .task {
            model.start(
                webPort: webPort,
                certURL: certURL,
                credentialsURL: credentialsURL)
        }
        .onDisappear { model.stop() }
    }

    /// 主机地址参考：本机每个有效 IPv4 × 本屏端口，一行一条（Moonlight 手动添加用）。
    /// 空串拼接后再交给 Text：避免端口被本地化格式插值加千分位。
    @ViewBuilder
    private var hostAddressesSection: some View {
        if !lanAddresses.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("主机地址（Moonlight 手动添加用）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(lanAddresses, id: \.self) { ip in
                    HStack(spacing: 8) {
                        let address = ip + ":" + String(port)
                        Text(address)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer(minLength: 8)
                        Button("复制") { AppController.copyToPasteboard(address) }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(cornerRadius: 10)
        }
    }

    private var webUIText: String {
        "https://localhost:\(webPort)"
    }

    private func selectedDeviceID(_ model: PairingModel) -> Bool {
        model.selectedDeviceID != nil
    }

    @ViewBuilder
    private var credentialsSection: some View {
        if let credentials = model.credentials {
            DisclosureGroup("Web UI 凭据（MoonRise 预置）") {
                HStack {
                    Text(credentials.username).font(.system(.caption, design: .monospaced))
                    Button("复制") { AppController.copyToPasteboard(credentials.username) }
                }
                HStack {
                    Text(credentials.password).font(.system(.caption, design: .monospaced))
                    Button("复制") { AppController.copyToPasteboard(credentials.password) }
                }
            }
            .font(.caption)
        }
    }
}
