import SwiftUI

extension Color {
    /// Creates a SwiftUI `Color` from a packed 24-bit `0xRRGGBB` integer.
    init(rgb: UInt32) {
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }
}

/// Official Swiss-style transit line badge colored with operator/line palette and accessible contrast text.
struct LineBadge: View {
    let name: String
    let mode: TransitMode
    let color: LineColorPair
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if !compact {
                Image(systemName: mode.symbolName)
                    .font(.caption2.weight(.semibold))
            }
            Text(name.isEmpty ? "—" : name)
                .font((compact ? Font.caption2 : Font.caption).weight(.bold))
                .lineLimit(1)
        }
        .foregroundStyle(Color(rgb: color.textRGB))
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 2 : 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(rgb: color.backgroundRGB))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    color.backgroundRGB == 0xFFFFFF ? Color.secondary.opacity(0.45) : .clear,
                    lineWidth: 1
                )
        )
    }
}

/// Compact delay indicator (`+3'`, `-1'`) or cancellation pill.
struct DelayPill: View {
    let delayMinutes: Int?
    let cancelled: Bool
    let i18n: I18n

    var body: some View {
        if cancelled {
            Text(i18n.t("Cancelled"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(.red))
        } else if let text = TransitFormat.delay(minutes: delayMinutes) {
            let isLate = (delayMinutes ?? 0) > 0
            Text(text)
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(isLate ? .red : .green)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    Capsule().fill((isLate ? Color.red : Color.green).opacity(0.14))
                )
        }
    }
}

/// Platform/pier/bay pill highlighting platform changes when `plannedLabel != label`.
struct PlatformPill: View {
    let quay: QuayInfo
    let i18n: I18n

    var body: some View {
        if let formatted = TransitFormat.platform(quay, i18n: i18n) {
            HStack(spacing: 4) {
                Text(formatted)
                    .font(.caption.weight(quay.isPlatformChanged ? .bold : .medium))
                if quay.isPlatformChanged, let planned = quay.plannedLabel {
                    Text(planned)
                        .font(.caption2)
                        .strikethrough()
                        .opacity(0.7)
                }
            }
            .foregroundStyle(quay.isPlatformChanged ? Color.red : Color.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(
                    quay.isPlatformChanged
                        ? Color.red.opacity(0.12)
                        : Color.secondary.opacity(0.12)
                )
            )
        }
    }
}

/// Toggle chip for transport mode filters in the planner.
struct ModeFilterChip: View {
    let mode: TransitMode
    let isSelected: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: mode.symbolName)
                    .font(.caption.weight(.semibold))
                Text(label)
                    .font(.caption.weight(.medium))
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.14))
            )
        }
        .buttonStyle(.plain)
    }
}

/// Inline status banner for network or timetable errors with optional retry action.
struct ErrorBanner: View {
    let message: String
    var retryTitle: String?
    var retryAction: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let retryTitle, let retryAction {
                Button(retryTitle, action: retryAction)
                    .font(.subheadline.weight(.semibold))
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
    }
}

/// Clean placeholder card when a list has no content yet.
struct EmptyStateView: View {
    let symbol: String
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
    }
}
