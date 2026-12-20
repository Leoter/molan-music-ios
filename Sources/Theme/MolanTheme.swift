import SwiftUI
import UIKit

/// 家族式统一视觉语言：对齐 LiveContainer + SideStoreLite + Reloc 的
/// 「暖纸白 · 薄荷浅绿 · 深松柏绿」双外观自适应色板。
enum MolanPalette {
    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    /// 暖纸奶油白（浅色） / 深松柏夜色（暗色）
    static let cream = dynamic(
        light: UIColor(red: 0.980, green: 0.977, blue: 0.957, alpha: 1),
        dark: UIColor(red: 0.080, green: 0.130, blue: 0.110, alpha: 1)
    )
    /// 悬浮圆角卡片底色
    static let surface = dynamic(
        light: UIColor(red: 1.000, green: 1.000, blue: 1.000, alpha: 1),
        dark: UIColor(red: 0.114, green: 0.178, blue: 0.150, alpha: 1)
    )
    /// 主墨绿文字
    static let ink = dynamic(
        light: UIColor(red: 0.140, green: 0.240, blue: 0.210, alpha: 1),
        dark: UIColor(red: 0.945, green: 0.960, blue: 0.945, alpha: 1)
    )
    /// 深松柏主强调色（暗色模式下自动提亮为清透薄荷绿）
    static let green = dynamic(
        light: UIColor(red: 0.190, green: 0.360, blue: 0.290, alpha: 1),
        dark: UIColor(red: 0.650, green: 0.860, blue: 0.740, alpha: 1)
    )
    /// 按钮文字色（始终在 green 背景上保持高对比度）
    static let onGreen = dynamic(
        light: UIColor(red: 1.000, green: 1.000, blue: 1.000, alpha: 1),
        dark: UIColor(red: 0.080, green: 0.150, blue: 0.120, alpha: 1)
    )
    /// 柔和灰绿副文案
    static let muted = dynamic(
        light: UIColor(red: 0.490, green: 0.560, blue: 0.490, alpha: 1),
        dark: UIColor(red: 0.620, green: 0.710, blue: 0.660, alpha: 1)
    )
    /// 薄荷浅绿 Hero 主视觉卡片底色
    static let mint = dynamic(
        light: UIColor(red: 0.875, green: 0.934, blue: 0.890, alpha: 1),
        dark: UIColor(red: 0.145, green: 0.245, blue: 0.200, alpha: 1)
    )
    /// 暖沙色次级胶囊 / 输入框底色
    static let sand = dynamic(
        light: UIColor(red: 0.934, green: 0.910, blue: 0.855, alpha: 1),
        dark: UIColor(red: 0.160, green: 0.230, blue: 0.195, alpha: 1)
    )
    /// 极细卡片边框
    static let border = dynamic(
        light: UIColor(red: 0.190, green: 0.360, blue: 0.290, alpha: 0.08),
        dark: UIColor(red: 0.750, green: 0.920, blue: 0.820, alpha: 0.10)
    )
    /// 柔和琥珀提示 / 警告色
    static let amber = Color(red: 0.84, green: 0.54, blue: 0.18)
    /// 柔和朱红错误 / 删除色
    static let crimson = Color(red: 0.80, green: 0.27, blue: 0.27)

    static let heroGradient = LinearGradient(
        colors: [mint, mint.opacity(0.84)],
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

/// 家族式大标题页首（与 SideStoreLite LiteHeading 完全同构）
struct MolanHeading<Trailing: View>: View {
    let eyebrow: String
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text(eyebrow)
                    .font(.caption2.weight(.bold))
                    .tracking(1.4)
                    .foregroundStyle(MolanPalette.muted)
                Text(title)
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(MolanPalette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(MolanPalette.muted)
            }
            Spacer(minLength: 8)
            trailing
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 10)
    }
}

extension MolanHeading where Trailing == EmptyView {
    init(eyebrow: String = "MOLAN / LITE", title: String, subtitle: String) {
        self.init(eyebrow: eyebrow, title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// 卡片修饰器（对齐 SideStoreLite 22/26 圆角呼吸感）
extension View {
    func molanCard(cornerRadius: CGFloat = 22, padding: CGFloat = 16) -> some View {
        self
            .padding(padding)
            .background(MolanPalette.surface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(MolanPalette.border, lineWidth: 1)
            )
    }

    func molanHeroCard(cornerRadius: CGFloat = 26, padding: CGFloat = 22) -> some View {
        self
            .padding(padding)
            .background(MolanPalette.heroGradient, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(MolanPalette.green.opacity(0.14), lineWidth: 1)
            )
    }
}

/// 家族式松柏绿主行动按钮
struct MolanPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(MolanPalette.onGreen)
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(
                MolanPalette.green.opacity(configuration.isPressed ? 0.82 : 1),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .opacity(isEnabled ? 1 : 0.42)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// 暖沙色次级胶囊标签按钮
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
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.caption.weight(.semibold))
                }
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(selected ? MolanPalette.onGreen : MolanPalette.ink)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(
                selected ? MolanPalette.green : MolanPalette.sand.opacity(0.75),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }
}

/// 平台彩色微徽章（克制协调，不喧宾夺主）
struct PlatformBadge: View {
    let platform: MusicPlatform

    var body: some View {
        Text(platform.shortLabel)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(MolanPalette.green)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(MolanPalette.mint, in: Capsule())
    }
}

/// 通用封面图组件（带平滑占位与缓存加载）
struct ArtworkView: View {
    let urlString: String?
    var size: CGFloat = 52
    var cornerRadius: CGFloat = 14

    var body: some View {
        Group {
            if let urlString, let url = URL(string: urlString), !urlString.isEmpty {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(MolanPalette.border, lineWidth: 0.8)
        )
    }

    private var placeholder: some View {
        ZStack {
            MolanPalette.mint
            Image(systemName: "waveform")
                .font(.system(size: size * 0.36, weight: .semibold))
                .foregroundStyle(MolanPalette.green)
        }
    }
}
