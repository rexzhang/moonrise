// GlassSurface.swift — Liquid Glass 统一表面构件（macOS 26+ 原生玻璃；低版本回退材质底色）。
// 全 App 的自定义表面/胶囊/玻璃容器/强调按钮都经这里出门控，保证形状与回退行为一致；
// 系统标准控件（Toggle/Picker/Form）与 MenuBarExtra 标准菜单不套玻璃，由系统负责。
// 规则：glassEffect 一律在布局与外观修饰之后应用；表面不加 interactive（可交互性由
// 玻璃按钮样式承担）；多玻璃元素共存的页面包 glassContainer。

import SwiftUI

extension Color {
    /// 品牌强调色：月光银蓝（冷调月光感，色相 0.64），单色双模——
    /// 浅色底对比 3.8:1、深色底对比 4.4:1（两档通用，不随外观切换）。
    /// 经 `.tint(Color.moonriseAccent)` 挂在场景根，全部 `.tint` 令牌随之流动。
    static let moonriseAccent = Color(
        red: 0x76 / 255.0, green: 0x80 / 255.0, blue: 0xB2 / 255.0, opacity: 1)
}

extension View {
    /// 玻璃分组表面（圆角矩形）。macOS 26 以下回退：控制底色 + 细描边。
    @ViewBuilder
    func glassSurface(cornerRadius: CGFloat, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if interactive {
                self.glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
            } else {
                self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            }
        } else {
            self.background(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color(nsColor: .controlBackgroundColor)))
            self.overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(Color.primary.opacity(0.08)))
        }
    }

    /// 玻璃胶囊（徽章/地址片）。tint 非空时玻璃带色；回退用传入的底色与描边透明度。
    @ViewBuilder
    func glassCapsule(tint: Color? = nil, fallbackFill: Color, fallbackStrokeOpacity: Double = 0.12) -> some View {
        if #available(macOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint), in: .capsule)
            } else {
                self.glassEffect(in: .capsule)
            }
        } else {
            self.background(Capsule().fill(fallbackFill))
            if fallbackStrokeOpacity > 0 {
                self.overlay(Capsule().stroke(Color.primary.opacity(fallbackStrokeOpacity)))
            }
        }
    }
}

/// 玻璃容器：macOS 26+ 用 GlassEffectContainer 让多个玻璃元素正确融合；
/// 低版本原样透传内容。
struct GlassSurfaceContainer<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

private struct ProminentGlassButton: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

extension View {
    /// 强调按钮：macOS 26+ 用玻璃强调样式；低版本回退 borderedProminent。
    func prominentGlassButton() -> some View {
        modifier(ProminentGlassButton())
    }
}
