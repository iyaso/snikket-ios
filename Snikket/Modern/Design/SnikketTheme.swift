//
// SnikketTheme.swift
//
// Modern Apple-native design tokens and iOS 26+ Liquid Glass helpers
// with graceful iOS 17–18 material fallbacks.
//

import SwiftUI

enum SnikketTheme {
    // MARK: - Brand & Semantic Palette
    static let accent = Color("snikketBlue", bundle: .main)
    static let accentFallback = Color(red: 0.05, green: 0.52, blue: 0.85)

    static let outgoingBubble = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.08, green: 0.45, blue: 0.82, alpha: 1.0)
            : UIColor(red: 0.05, green: 0.50, blue: 0.90, alpha: 1.0)
    })

    static let incomingBubble = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.16, green: 0.17, blue: 0.19, alpha: 1.0)
            : UIColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 1.0)
    })

    static let chatCanvas = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.06, green: 0.07, blue: 0.09, alpha: 1.0)
            : UIColor(red: 0.97, green: 0.98, blue: 0.99, alpha: 1.0)
    })

    static let surfacePrimary = Color(uiColor: .systemBackground)
    static let surfaceGrouped = Color(uiColor: .systemGroupedBackground)
    static let surfaceSecondary = Color(uiColor: .secondarySystemGroupedBackground)
    static let surfaceTertiary = Color(uiColor: .tertiarySystemGroupedBackground)

    static let onlineGreen = Color(red: 0.18, green: 0.78, blue: 0.42)
    static let awayAmber = Color(red: 0.96, green: 0.68, blue: 0.14)
    static let busyRed = Color(red: 0.92, green: 0.28, blue: 0.26)
    static let offlineGray = Color.secondary.opacity(0.45)

    // MARK: - Layout & Geometry Tokens
    enum Spacing {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 20
        static let xl: CGFloat = 28
    }

    enum Radius {
        static let small: CGFloat = 10
        static let card: CGFloat = 18
        static let bubble: CGFloat = 18
        static let bubbleTail: CGFloat = 6
        static let pill: CGFloat = 999
    }

    // MARK: - Deterministic Avatar Palette
    static let avatarGradients: [(Color, Color)] = [
        (Color(red: 0.10, green: 0.56, blue: 0.95), Color(red: 0.04, green: 0.38, blue: 0.80)),
        (Color(red: 0.13, green: 0.73, blue: 0.55), Color(red: 0.06, green: 0.53, blue: 0.42)),
        (Color(red: 0.96, green: 0.52, blue: 0.24), Color(red: 0.84, green: 0.34, blue: 0.16)),
        (Color(red: 0.62, green: 0.36, blue: 0.92), Color(red: 0.44, green: 0.22, blue: 0.78)),
        (Color(red: 0.91, green: 0.32, blue: 0.50), Color(red: 0.74, green: 0.18, blue: 0.38)),
        (Color(red: 0.18, green: 0.67, blue: 0.82), Color(red: 0.09, green: 0.48, blue: 0.66)),
        (Color(red: 0.88, green: 0.64, blue: 0.16), Color(red: 0.73, green: 0.47, blue: 0.08)),
    ]

    static func gradient(for seed: String) -> LinearGradient {
        var hash: UInt64 = 5381
        for byte in seed.lowercased().utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        let pair = avatarGradients[Int(hash % UInt64(avatarGradients.count))]
        return LinearGradient(colors: [pair.0, pair.1], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func initials(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "?" }
        let clean = trimmed.split(separator: "@").first.map(String.init) ?? trimmed
        let parts = clean.split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == "_" || $0 == "-" })
        if parts.count >= 2, let a = parts[0].first, let b = parts[1].first {
            return String([a, b]).uppercased()
        }
        return String(clean.prefix(2)).uppercased()
    }
}

// MARK: - Liquid Glass Container (iOS 26+ with iOS 17–18 Fallback)

struct SnikketGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 16, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

// MARK: - Liquid Glass Modifiers

struct SnikketGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let shape: S
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    shape.fill(tint?.opacity(0.18) ?? SnikketTheme.surfaceSecondary)
                )
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
        } else if #available(iOS 26, *) {
            let base: Glass = {
                var glass = Glass.regular
                if let tint {
                    glass = glass.tint(tint)
                }
                if interactive {
                    glass = glass.interactive()
                }
                return glass
            }()
            content.glassEffect(base, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay {
                    if let tint {
                        shape.fill(tint.opacity(0.12))
                    }
                }
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
        }
    }
}

extension View {
    func snikketGlassSurface<S: InsettableShape>(
        in shape: S = RoundedRectangle(cornerRadius: SnikketTheme.Radius.card, style: .continuous),
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(SnikketGlassSurfaceModifier(shape: shape, tint: tint, interactive: interactive))
    }

    @ViewBuilder
    func snikketPrimaryButtonStyle() -> some View {
        if #available(iOS 26, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    func snikketSecondaryButtonStyle() -> some View {
        if #available(iOS 26, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}
