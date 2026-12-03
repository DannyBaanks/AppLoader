import SwiftUI

// MARK: - AppLoader Design System (Teacher Claude Playbook v0.2)
// Tokens adaptativos claro/oscuro, shape lock continuo y color reservado para atención/acción.

enum ALSpacing {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let touchMin: CGFloat = 44
}

enum ALRadius {
    static let badge: CGFloat = 6
    static let control: CGFloat = 10
    static let card: CGFloat = 14
}

enum ALShape {
    static var badge: RoundedRectangle { RoundedRectangle(cornerRadius: ALRadius.badge, style: .continuous) }
    static var control: RoundedRectangle { RoundedRectangle(cornerRadius: ALRadius.control, style: .continuous) }
    static var card: RoundedRectangle { RoundedRectangle(cornerRadius: ALRadius.card, style: .continuous) }
}

enum ALColor {
    static let canvas = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let surfaceMuted = Color(uiColor: .tertiarySystemGroupedBackground)
    static let separator = Color(uiColor: .separator).opacity(0.45)

    static let textPrimary = Color.primary
    static let textSecondary = Color.secondary

    // R18: color solo cuando pide atención o marca la acción principal.
    static let accent = Color.accentColor
    static let attention = Color.orange
    static let danger = Color.red
    static let ok = Color.green
}

enum ALMotion {
    static func easeOut(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.22)
    }
}

/// Estado compacto que permanece neutro cuando todo está bien y usa color solo si requiere atención (R18).
struct ALStatusRowItem: View {
    let title: String
    let value: String
    let icon: String
    let needsAttention: Bool

    var body: some View {
        HStack(spacing: ALSpacing.sm) {
            Image(systemName: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(needsAttention ? ALColor.attention : ALColor.textSecondary)
                .frame(width: ALSpacing.xl, alignment: .center)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: ALSpacing.xxs) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(ALColor.textSecondary)
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(needsAttention ? ALColor.attention : ALColor.textPrimary)
            }

            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Etiqueta de modalidad sobria (shape lock continuo, neutra por defecto).
struct ALTag: View {
    let text: String
    var tone: Tone = .neutral

    enum Tone {
        case neutral
        case attention
        case danger
    }

    private var fg: Color {
        switch tone {
        case .neutral: return ALColor.textSecondary
        case .attention: return ALColor.attention
        case .danger: return ALColor.danger
        }
    }

    private var bg: Color {
        switch tone {
        case .neutral: return ALColor.surfaceMuted
        case .attention: return ALColor.attention.opacity(0.14)
        case .danger: return ALColor.danger.opacity(0.14)
        }
    }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, ALSpacing.sm)
            .padding(.vertical, ALSpacing.xxs)
            .background(bg, in: ALShape.badge)
    }
}

/// Encabezado de sección para la pantalla producto (AppsTabView).
struct ALSectionHeader: View {
    let title: String
    let count: Int
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: ALSpacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: ALSpacing.xs) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(ALColor.textPrimary)
                Text("\(count)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(ALColor.textSecondary)
                Spacer(minLength: 0)
            }
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(ALColor.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
