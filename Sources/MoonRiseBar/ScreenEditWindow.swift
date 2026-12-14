// ScreenEditWindow.swift — 屏幕修改视图（SwiftUI）：修改 / 添加双模式，
// 由 MoonRiseApp.swift 的 WindowGroup / Window 场景承载（窗口尺寸随内容自适应）。
// 预设下拉（分组，HiDPI 标记为文字）联动填充；下方按当前草稿给出系统设置分辨率指引；应用 = 校验 → rebuild / create；无删除（在设置窗口屏幕页）。

import SwiftUI
import MoonRiseCore

/// 窗口模式。
enum ScreenEditMode {
    /// 修改既有屏（应用 = 该屏销毁重建；停用屏只写配置）。
    case edit(DisplayConfig)
    /// 添加模式（应用 = 创建，编号/命名/端口由 AppController 分配）。
    case add(initialName: String)
}

struct ScreenEditView: View {
    let mode: ScreenEditMode
    let streaming: Bool
    let others: [DisplayConfig]
    /// 应用回调：第二参为就地报错（非 nil = 失败，窗口保持）。
    let onApply: (DisplayConfig, @escaping @MainActor (String?) -> Void) -> Void
    let onClose: () -> Void

    @State private var name: String
    @State private var widthText: String
    @State private var heightText: String
    @State private var refreshRate: Int
    @State private var hiDPI: Bool
    @State private var presetID: String
    @State private var inlineError: String?

    private static let customPresetID = "custom"
    private static let baseRefreshChoices = [30, 60, 75, 120]
    private let original: DisplayConfig?
    private let initialName: String

    init(mode: ScreenEditMode, streaming: Bool, others: [DisplayConfig],
         onApply: @escaping (DisplayConfig, @escaping @MainActor (String?) -> Void) -> Void,
         onClose: @escaping () -> Void) {
        self.mode = mode
        self.streaming = streaming
        self.others = others
        self.onApply = onApply
        self.onClose = onClose

        let base: DisplayConfig
        let initialAutoName: String
        switch mode {
        case .edit(let display):
            base = display
            initialAutoName = display.name
        case .add(let initialName):
            base = DisplayConfig(slotNumber: 0, name: initialName, width: 2560, height: 1600, refreshRate: 60)
            initialAutoName = initialName
        }
        self.original = mode.editDisplay
        self.initialName = initialAutoName
        _name = State(initialValue: initialAutoName)
        _widthText = State(initialValue: String(base.width))
        _heightText = State(initialValue: String(base.height))
        _refreshRate = State(initialValue: base.refreshRate)
        _hiDPI = State(initialValue: base.hiDPI)
        _presetID = State(initialValue: Self.matchingPresetID(for: base))
    }

    private var isAdd: Bool {
        if case .add = mode { return true }
        return false
    }

    private var disabledScreen: Bool {
        original?.enabled == false
    }

    private var applyTitle: String {
        if isAdd { return "添加" }
        let streamingSuffix = streaming ? "（将短暂中断串流）" : ""
        return "应用修改\(streamingSuffix)"
    }

    private var candidateName: String {
        name.isEmpty ? initialName : name
    }

    private static func matchingPresetID(for display: DisplayConfig) -> String {
        DisplayPresets.all.first {
            $0.width == display.width
                && $0.height == display.height
                && $0.refreshRate == display.refreshRate
                && $0.hiDPI == display.hiDPI
        }?.id ?? customPresetID
    }

    /// 固定档位之外的合法现值也并入选项，避免 Picker 空白。
    private var refreshChoices: [Int] {
        let validRange = DisplaySpec.minRefreshRate...DisplaySpec.maxRefreshRate
        guard validRange.contains(refreshRate),
              !Self.baseRefreshChoices.contains(refreshRate) else {
            return Self.baseRefreshChoices
        }
        return (Self.baseRefreshChoices + [refreshRate]).sorted()
    }

    /// 预设只回填规格；回填不经过手改绑定，因此不会立刻退回「自定义」。
    private var presetSelection: Binding<String> {
        Binding(
            get: { presetID },
            set: { newValue in
                presetID = newValue
                guard let preset = DisplayPresets.all.first(where: { $0.id == newValue }) else { return }
                widthText = String(preset.width)
                heightText = String(preset.height)
                refreshRate = preset.refreshRate
                hiDPI = preset.hiDPI
            })
    }

    private var widthBinding: Binding<String> {
        Binding(
            get: { widthText },
            set: { widthText = $0; presetID = Self.customPresetID })
    }

    private var heightBinding: Binding<String> {
        Binding(
            get: { heightText },
            set: { heightText = $0; presetID = Self.customPresetID })
    }

    private var refreshBinding: Binding<Int> {
        Binding(
            get: { refreshRate },
            set: { refreshRate = $0; presetID = Self.customPresetID })
    }

    private var hiDPIBinding: Binding<Bool> {
        Binding(
            get: { hiDPI },
            set: { hiDPI = $0; presetID = Self.customPresetID })
    }

    private func parsedDimension(_ text: String) -> Int? {
        Int(text.trimmingCharacters(in: .whitespaces))
    }

    /// 指引与提交共用同一份有效草稿。
    private var draftSpec: DisplaySpec? {
        guard let width = parsedDimension(widthText),
              let height = parsedDimension(heightText) else { return nil }
        let spec = DisplaySpec(
            name: candidateName,
            width: width,
            height: height,
            refreshRate: refreshRate,
            hiDPI: hiDPI)
        return try? spec.validated()
    }

    private var invalidDraftMessage: String {
        if parsedDimension(widthText) == nil { return "宽度需为十进制整数" }
        if parsedDimension(heightText) == nil { return "高度需为十进制整数" }
        return "宽高需在 \(DisplaySpec.minDimension)–\(DisplaySpec.maxDimension) 范围内"
    }

    private var guidanceTiming: String {
        if isAdd { return "添加后" }
        if disabledScreen { return "启用后" }
        return "应用后"
    }

    private var equivalentResolutionText: String {
        guard let spec = draftSpec, spec.hiDPI, spec.modeSpecs.count > 1 else { return "—" }
        return "\(spec.logicalWidth) × \(spec.logicalHeight)"
    }

    private var equivalentResolutionDetail: String {
        guard let spec = draftSpec else { return "宽高输入无效" }
        guard spec.modeSpecs.count > 1 else {
            return "任一边小于 \(DisplaySpec.minDimension * 2) 时不声明半尺寸模式"
        }
        return "像素 \(spec.width) × \(spec.height) 的 2× 逻辑尺寸"
    }

    private func guidanceLines(for spec: DisplaySpec) -> [String] {
        let modes = spec.modeSpecs
        let primaryWidth = modes[0][0].intValue
        let primaryHeight = modes[0][1].intValue
        let target = "「\(candidateName)」"
        var lines: [String] = []

        if modes.count > 1 {
            let logicalWidth = modes[1][0].intValue
            let logicalHeight = modes[1][1].intValue
            lines.append("• \(guidanceTiming)：系统设置 → 显示器，选中\(target)，选「看起来像 \(logicalWidth) × \(logicalHeight)」")
            lines.append("• Moonlight：分辨率 \(primaryWidth) × \(primaryHeight)，全屏")
            if primaryWidth % 2 != 0 || primaryHeight % 2 != 0 {
                lines.append("• 宽或高为奇数：逻辑尺寸取整数除法，全倍 Retina 请用偶数宽高")
            }
        } else if spec.hiDPI {
            lines.append("• \(guidanceTiming)：系统设置 → 显示器，选中\(target)，选 \(primaryWidth) × \(primaryHeight)")
            lines.append("• 任一边小于 \(DisplaySpec.minDimension * 2) 时不声明半尺寸模式；需要 Retina 请调大宽高")
            lines.append("• Moonlight：分辨率 \(primaryWidth) × \(primaryHeight)，全屏")
        } else {
            lines.append("• \(guidanceTiming)：系统设置 → 显示器，选中\(target)，选 \(primaryWidth) × \(primaryHeight)（1:1）")
            lines.append("• Moonlight：分辨率 \(primaryWidth) × \(primaryHeight)，全屏")
        }

        lines.append("• 找不到目标值时打开「显示所有分辨率」")
        if let identityNote {
            lines.append("• \(identityNote)")
        }
        return lines
    }

    private var identityNote: String? {
        guard !isAdd, let original else { return nil }
        let widthChanged = parsedDimension(widthText) != original.width
        let heightChanged = parsedDimension(heightText) != original.height
        guard candidateName != original.name || widthChanged || heightChanged else { return nil }
        if disabledScreen {
            return "名称或尺寸改变后，该屏按新身份重建；启用后请重新核对该屏的分辨率与排列"
        }
        return "名称或尺寸改变后，该屏按新身份重建，请重新核对该屏的分辨率与排列"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if disabledScreen {
                Text("停用中：修改将在启用后生效")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            GlassSurfaceContainer(spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsGroupBox(title: "预设") {
                        RichRow(symbol: "square.grid.2x2", title: "选择预设",
                                detail: "选择后填充下方规格；手改任一规格回到自定义") {
                            Picker("", selection: presetSelection) {
                                Text("自定义（当前值）").tag(ScreenEditView.customPresetID)
                                Section("MacBook") {
                                    ForEach(DisplayPresets.macbook) { presetTag($0) }
                                }
                                Section("iPad") {
                                    ForEach(DisplayPresets.ipad) { presetTag($0) }
                                }
                                Section("Apple 显示器") {
                                    ForEach(DisplayPresets.appleDisplay) { presetTag($0) }
                                }
                                Section("通用") {
                                    ForEach(DisplayPresets.general) { presetTag($0) }
                                }
                            }
                            .labelsHidden()
                            .frame(width: 220)
                        }
                    }
                    SettingsGroupBox(title: "规格") {
                        RichRow(symbol: "character.cursor.ibeam", title: "名称",
                                detail: !isAdd && name != original?.name
                                    ? "⚠ 改名将重置该屏位置与 Retina 记忆"
                                    : "客户端连接后显示的主机名") {
                            TextField("", text: $name)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 200)
                        }
                        Divider()
                        RichRow(symbol: "ruler", title: "分辨率",
                                detail: "范围 64–16384；HiDPI 建议偶数尺寸") {
                            HStack(spacing: 8) {
                                TextField("宽", text: widthBinding)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 78)
                                TextField("高", text: heightBinding)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 78)
                            }
                        }
                        Divider()
                        RichRow(symbol: "display.2", title: "HiDPI",
                                detail: "逻辑模式由系统倍化合成，Moon 端全倍 Retina") {
                            Toggle("", isOn: hiDPIBinding)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .accessibilityLabel("HiDPI")
                        }
                        if hiDPI {
                            Divider()
                            RichRow(symbol: "rectangle.on.rectangle", title: "等效分辨率",
                                    detail: equivalentResolutionDetail) {
                                Text(equivalentResolutionText)
                                    .font(.body.weight(.medium).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Divider()
                        RichRow(symbol: "speedometer", title: "刷新率",
                                detail: "虚拟屏支持的固定刷新档位") {
                            Picker("", selection: refreshBinding) {
                                ForEach(refreshChoices, id: \.self) { Text("\($0) Hz").tag($0) }
                            }
                            .labelsHidden()
                            .frame(width: 200)
                        }
                    }
                    SettingsGroupBox(title: "系统设置指引") {
                        VStack(alignment: .leading, spacing: 4) {
                            if let spec = draftSpec {
                                let lines = guidanceLines(for: spec)
                                ForEach(lines, id: \.self) { Text($0) }
                            } else {
                                Text("修正后显示应选分辨率：\(invalidDraftMessage)")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                    }
                }
            }
            if let inlineError {
                Text("✗ \(inlineError)")
                    .font(.caption)
                    .foregroundColor(.red)
            }
            HStack {
                Spacer()
                Button("取消") { onClose() }
                Button(applyTitle) { apply() }
                    .keyboardShortcut(.return)
                    .prominentGlassButton()
            }
        }
        .padding(16)
        .frame(width: 450)
    }

    private func presetTag(_ preset: DisplayPreset) -> some View {
        Text("\(preset.name)  \(preset.width)×\(preset.height)\(preset.hiDPI ? " · HiDPI" : "")")
            .tag(preset.id)
    }

    private func apply() {
        inlineError = nil
        let candidateName = self.candidateName
        guard let width = parsedDimension(widthText) else {
            inlineError = "宽度需为十进制整数"
            return
        }
        guard let height = parsedDimension(heightText) else {
            inlineError = "高度需为十进制整数"
            return
        }
        let candidate: DisplayConfig
        switch mode {
        case .edit(let originalDisplay):
            candidate = DisplayConfig(
                id: originalDisplay.id,
                slotNumber: originalDisplay.slotNumber,
                name: candidateName,
                width: width,
                height: height,
                refreshRate: refreshRate,
                hiDPI: hiDPI,
                enabled: originalDisplay.enabled,
                sunshinePort: originalDisplay.sunshinePort)
        case .add:
            candidate = DisplayConfig(
                slotNumber: 0,
                name: candidateName,
                width: width,
                height: height,
                refreshRate: refreshRate,
                hiDPI: hiDPI,
                enabled: true)
        }
        do {
            try ScreenChangeValidator.validate(candidate, others: others)
        } catch {
            inlineError = error.localizedDescription
            return
        }
        onApply(candidate) { errorMessage in
            inlineError = errorMessage
        }
    }
}

private extension ScreenEditMode {
    var editDisplay: DisplayConfig? {
        if case .edit(let display) = self { return display }
        return nil
    }
}
