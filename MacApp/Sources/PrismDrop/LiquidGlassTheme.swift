import SwiftUI

// MARK: - Refined Vault Palette (Brushed Titanium & Champagne Gold — zero neon purple)

enum VaultTheme {
    /// Subtle warm brushed champagne gold for lock/vault primary actions
    static let gold = Color(red: 0.78, green: 0.65, blue: 0.38)
    /// Deep burnished bronze-gold for gradient depth
    static let goldDeep = Color(red: 0.58, green: 0.46, blue: 0.24)
    /// Architectural cool slate titanium for glass tints & selection rings
    static let titanium = Color(red: 0.45, green: 0.52, blue: 0.60)
    /// Neutral graphite for monochrome lock badges
    static let graphite = Color(red: 0.22, green: 0.24, blue: 0.28)
}

// MARK: - Liquid Glass Design System (macOS 26+ native glass + accessibility fallbacks)

/// Refractive glass card container with specular top-left rim highlight,
/// subtle depth shadow, and automatic Reduce Transparency / Increase Contrast support.
struct LiquidGlassCard<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    var cornerRadius: CGFloat = 18
    var tint: Color? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content()
            .background {
                if reduceTransparency {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                } else {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if let tint {
                            shape.fill(tint.opacity(colorScheme == .dark ? 0.12 : 0.08))
                        }
                        // Soft internal refraction sheen
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(colorScheme == .dark ? 0.14 : 0.42),
                                    Color.white.opacity(0.02),
                                    Color.clear,
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                    .glassEffect(.regular, in: shape)
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(contrast == .increased ? 0.65 : (colorScheme == .dark ? 0.28 : 0.72)),
                            Color.white.opacity(colorScheme == .dark ? 0.06 : 0.22),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: contrast == .increased ? 1.5 : 1
                )
            }
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08), radius: 14, y: 6)
    }
}

/// Interactive pill badge / button styled with Liquid Glass.
struct GlassPillButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var prominent: Bool = false
    var tint: Color = .accentColor

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule(style: .continuous)
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background {
                if prominent {
                    shape.fill(
                        LinearGradient(
                            colors: [tint, tint.opacity(0.78)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                } else if reduceTransparency {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                } else {
                    shape.fill(.thinMaterial)
                        .glassEffect(.regular.interactive(), in: shape)
                }
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(prominent ? 0.32 : 0.2), lineWidth: 0.9)
            }
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.2, bounce: 0.35), value: configuration.isPressed)
    }
}

/// Compact tag badge for quality / codec / stream kind.
struct GlassBadge: View {
    var text: String
    var color: Color = .accentColor

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .bold, design: .rounded))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .foregroundStyle(color)
            .background(color.opacity(0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.32), lineWidth: 0.7))
    }
}

// MARK: - IDM-style Segmented Chunk Bar

/// Visualises multi-connection pieces / HLS-DASH segments filling in parallel.
struct SegmentProgressBar: View {
    var chunkMap: [Double]
    var fallbackFraction: Double
    var tint: Color = .accentColor

    var body: some View {
        GeometryReader { geo in
            let cells = chunkMap.isEmpty ? [fallbackFraction] : chunkMap
            HStack(spacing: cells.count > 1 ? 2 : 0) {
                ForEach(Array(cells.enumerated()), id: \.offset) { _, fill in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.1))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [tint, tint.opacity(0.72)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .scaleEffect(x: max(0, min(1, fill)), y: 1, anchor: .leading)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: 7)
    }
}

// MARK: - Live Speed Sparkline

struct SpeedSparkline: View {
    var samples: [Double]

    var body: some View {
        GeometryReader { geo in
            let maxVal = max(samples.max() ?? 1, 1024 * 128)
            let w = geo.size.width
            let h = geo.size.height
            let step = samples.count > 1 ? w / CGFloat(samples.count - 1) : w

            Path { path in
                for (i, v) in samples.enumerated() {
                    let x = CGFloat(i) * step
                    let y = h - CGFloat(v / maxVal) * (h - 4) - 2
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            .stroke(
                LinearGradient(colors: [.cyan, .blue], startPoint: .leading, endPoint: .trailing),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            )

            Path { path in
                for (i, v) in samples.enumerated() {
                    let x = CGFloat(i) * step
                    let y = h - CGFloat(v / maxVal) * (h - 4) - 2
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
                path.addLine(to: CGPoint(x: w, y: h))
                path.addLine(to: CGPoint(x: 0, y: h))
                path.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: [Color.cyan.opacity(0.28), Color.blue.opacity(0.02)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .frame(height: 34)
    }
}

// MARK: - Formatting helpers

enum Formatters {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func speed(_ bps: Double) -> String {
        guard bps > 1 else { return "0 KB/s" }
        return "\(ByteCountFormatter.string(fromByteCount: Int64(bps), countStyle: .file))/s"
    }

    static func eta(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds > 0 else { return "—" }
        let s = Int(seconds.rounded())
        if s >= 3600 { return String(format: "%dh %dm", s / 3600, (s % 3600) / 60) }
        if s >= 60 { return String(format: "%dm %02ds", s / 60, s % 60) }
        return "\(s)s"
    }

    static func duration(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        let s = Int(seconds.rounded())
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
