import SwiftUI

/// 아이패드 운영체제 26의 진짜 리퀴드 글래스를 쓰고, 그보다 낮으면 머티리얼로 대신한다.
extension View {
    @ViewBuilder
    func glassCard(cornerRadius: CGFloat = 28, tint: Color? = nil, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26, *) {
            self.glassEffect(Self.glass(tint: tint, interactive: interactive), in: shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .background((tint ?? .clear).opacity(0.25), in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.15), lineWidth: 1))
        }
    }

    @ViewBuilder
    func glassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            self.glassEffect(Self.glass(tint: tint, interactive: interactive), in: Capsule())
        } else {
            self
                .background(.ultraThinMaterial, in: Capsule())
                .background((tint ?? .clear).opacity(0.25), in: Capsule())
        }
    }

    @available(iOS 26, *)
    fileprivate static func glass(tint: Color?, interactive: Bool) -> Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        if interactive { g = g.interactive() }
        return g
    }
}

/// 여러 유리 조각이 서로 녹아 붙어 보이도록 묶는 틀. 낮은 운영체제에서는 그냥 내용만 보인다.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 16
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

/// 유리 버튼 모양. 26 이상에서는 기본 유리 버튼 모양을 쓴다.
struct GlassButtonModifier: ViewModifier {
    var prominent: Bool = false
    var tint: Color? = nil

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            if prominent {
                content.buttonStyle(.glassProminent).tint(tint)
            } else {
                content.buttonStyle(.glass).tint(tint)
            }
        } else {
            content.buttonStyle(.bordered).tint(tint)
        }
    }
}

extension View {
    func glassButton(prominent: Bool = false, tint: Color? = nil) -> some View {
        modifier(GlassButtonModifier(prominent: prominent, tint: tint))
    }
}

enum Palette {
    static let spotifyGreen = Color(red: 0.118, green: 0.843, blue: 0.376)
    static let meeting = Color(red: 0.95, green: 0.71, blue: 0.27)
    static let workday = Color(red: 0.50, green: 0.70, blue: 1.0)
    static let overtime = Color(red: 0.71, green: 0.55, blue: 1.0)
    static let dim = Color.white.opacity(0.7)
}
