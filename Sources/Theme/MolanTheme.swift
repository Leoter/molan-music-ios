import SwiftUI
import UIKit

/// 仿 Apple Music 纯正 iOS 原生视觉体系
/// - 主强调色：Apple Music 经典绯红 `#FA2D48`（暗色 `#FF375F`）
/// - 画布/卡片：原生 iOS 语义系统色（浅色纯白 / 暗色 OLED 纯黑）+ 毛玻璃材质
/// - 保留 `MolanPalette` 命名以保持全工程零破坏兼容
enum MolanPalette {
    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    /// Apple Music 经典主色（绯红/玫瑰红）
    static let accent = dynamic(
        light: UIColor(red: 0.980, green: 0.176, blue: 0.282, alpha: 1), // #FA2D48
        dark: UIColor(red: 1.000, green: 0.216, blue: 0.373, alpha: 1)   // #FF375F
    )
    /// 兼容旧名 `green`，全局无缝切换为 Apple Music 绯红强调色
    static let green = accent
    static let onGreen = Color.white

    /// 系统画布底色（浅色纯白 / 暗色 OLED 纯黑）
    static let cream = Color(uiColor: .systemBackground)
    /// 分组列表底色（设置页 insetGrouped）
    static let groupedBackground = Color(uiColor: .systemGroupedBackground)
    /// 卡片表面色
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    /// 次级胶囊/输入框填充色
    static let sand = Color(uiColor: .tertiarySystemFill)
    /// 轻绯红底色（对应 Apple Music 浅粉高亮胶囊/卡片）
    static let mint = dynamic(
        light: UIColor(red: 0.980, green: 0.176, blue: 0.282, alpha: 0.11),
        dark: UIColor(red: 1.000, green: 0.216, blue: 0.373, alpha: 0.18)
    )
    /// 主文字与次级文字
    static let ink = Color(uiColor: .label)
    static let muted = Color(uiColor: .secondaryLabel)
    /// 原生发丝分割线
    static let border = Color(uiColor: .separator).opacity(0.45)

    static let amber = Color(red: 1.0, green: 0.58, blue: 0.0)
    static let crimson = Color(red: 0.98, green: 0.18, blue: 0.28)

    static let appleRedGradient = LinearGradient(
        colors: [
            Color(red: 0.996, green: 0.361, blue: 0.447),
            Color(red: 0.980, green: 0.137, blue: 0.231)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    @MainActor static func hapticLight() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    @MainActor static func hapticMedium() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    @MainActor static func hapticSuccess() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    @MainActor static func hapticWarning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}

/// 兼容旧卡片修饰器（升级为 Apple Music 原生柔和卡片）
extension View {
    func molanCard(cornerRadius: CGFloat = 14, padding: CGFloat = 14) -> some View {
        self
            .padding(padding)
            .background(MolanPalette.surface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    func molanHeroCard(cornerRadius: CGFloat = 18, padding: CGFloat = 18) -> some View {
        self
            .padding(padding)
            .background(MolanPalette.surface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(MolanPalette.border, lineWidth: 0.5)
            )
    }
}

/// Apple Music 风格主按钮（经典红胶囊/圆角按钮）
struct MolanPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                MolanPalette.accent.opacity(configuration.isPressed ? 0.78 : 1),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Apple Music 风格胶囊筛选标签
struct MolanChipButton: View {
    let title: String
    var icon: String? = nil
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            MolanPalette.hapticLight()
            action()
        } label: {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.caption2.weight(.semibold))
                }
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(selected ? Color.white : MolanPalette.ink)
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(
                selected ? MolanPalette.accent : Color(uiColor: .secondarySystemFill),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }
}

/// 精巧平台徽章
struct PlatformBadge: View {
    let platform: MusicPlatform

    var body: some View {
        Text(platform.shortLabel)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(MolanPalette.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(MolanPalette.mint, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// Apple Music 标志性「无损 / Lossless」小徽标
struct LosslessBadgeView: View {
    let label: String
    var lightOnDark: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "waveform")
                .font(.system(size: 9, weight: .bold))
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(lightOnDark ? Color.white.opacity(0.92) : MolanPalette.muted)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            lightOnDark ? Color.white.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }
}

/// 从专辑封面实时提取主色调与辅色调（用于 Apple Music 沉浸式动态流体背景）
extension UIImage {
    func extractAmbientColors() -> (primary: Color, secondary: Color) {
        let size = CGSize(width: 12, height: 12)
        UIGraphicsBeginImageContextWithOptions(size, true, 1)
        draw(in: CGRect(origin: .zero, size: size))
        let thumb = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()

        guard let cg = thumb?.cgImage,
              let data = cg.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data) else {
            return (Color(red: 0.34, green: 0.12, blue: 0.18), Color(red: 0.12, green: 0.10, blue: 0.16))
        }

        let bpp = cg.bitsPerPixel / 8
        let bpr = cg.bytesPerRow
        var r1 = 0.0, g1 = 0.0, b1 = 0.0, c1 = 0.0
        var r2 = 0.0, g2 = 0.0, b2 = 0.0, c2 = 0.0

        for y in 0..<cg.height {
            for x in 0..<cg.width {
                let off = y * bpr + x * bpp
                let r = Double(ptr[off]) / 255.0
                let g = Double(ptr[off + 1]) / 255.0
                let b = Double(ptr[off + 2]) / 255.0
                if y < cg.height / 2 {
                    r1 += r; g1 += g; b1 += b; c1 += 1
                } else {
                    r2 += r; g2 += g; b2 += b; c2 += 1
                }
            }
        }

        // 适度压暗并提高饱和度，保证纯白歌词与按钮在任何封面下都保持极高可读性
        func tone(_ r: Double, _ g: Double, _ b: Double, scale: Double) -> Color {
            let rr = min(0.68, max(0.08, r * scale))
            let gg = min(0.62, max(0.08, g * scale))
            let bb = min(0.68, max(0.08, b * scale))
            return Color(red: rr, green: gg, blue: bb)
        }

        let p = tone(r1 / max(1, c1), g1 / max(1, c1), b1 / max(1, c1), scale: 0.72)
        let s = tone(r2 / max(1, c2), g2 / max(1, c2), b2 / max(1, c2), scale: 0.45)
        return (p, s)
    }
}
