import SwiftUI

/// 主题色，学 XMGO 的做法：全 App 跟随，设置里可换。
enum ThemeColor: String, CaseIterable, Identifiable {
    case blue
    case orange
    case green
    case purple
    case pink
    case red

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blue: return "蓝"
        case .orange: return "橙"
        case .green: return "绿"
        case .purple: return "紫"
        case .pink: return "粉"
        case .red: return "红"
        }
    }

    var color: Color {
        switch self {
        case .blue: return Color(red: 0.04, green: 0.52, blue: 1.0)
        case .orange: return Color(red: 0.91, green: 0.33, blue: 0.18)
        case .green: return Color(red: 0.19, green: 0.82, blue: 0.35)
        case .purple: return Color(red: 0.75, green: 0.35, blue: 0.95)
        case .pink: return Color(red: 1.0, green: 0.35, blue: 0.60)
        case .red: return Color(red: 1.0, green: 0.23, blue: 0.19)
        }
    }
}

extension View {
    /// XMGO 同款玻璃卡片：regular 玻璃 + 连续圆角。
    func glassCard(cornerRadius: CGFloat = 20, interactive: Bool = false) -> some View {
        self.glassEffect(
            interactive ? .regular.interactive() : .regular,
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
    }
}
