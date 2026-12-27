import SwiftUI

struct KeyboardStageRGBA: Equatable, Sendable {
    var red: Float
    var green: Float
    var blue: Float
    var alpha: Float

    init(_ red: Float, _ green: Float, _ blue: Float, _ alpha: Float = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    var luminance: Float {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    var color: Color {
        Color(
            .sRGB,
            red: Double(red),
            green: Double(green),
            blue: Double(blue),
            opacity: Double(alpha)
        )
    }

    func interpolated(to destination: Self, progress: Float) -> Self {
        let amount = min(1, max(0, progress))
        return Self(
            red + (destination.red - red) * amount,
            green + (destination.green - green) * amount,
            blue + (destination.blue - blue) * amount,
            alpha + (destination.alpha - alpha) * amount
        )
    }

    var relativeLuminance: Float {
        func linearized(_ component: Float) -> Float {
            if component <= 0.04045 {
                return component / 12.92
            }
            return pow((component + 0.055) / 1.055, 2.4)
        }

        return 0.2126 * linearized(red)
            + 0.7152 * linearized(green)
            + 0.0722 * linearized(blue)
    }

    func contrastRatio(with other: Self) -> Float {
        let lighter = max(relativeLuminance, other.relativeLuminance)
        let darker = min(relativeLuminance, other.relativeLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

struct KeyboardStageSurfaceStyle: Equatable, Sendable {
    var fill: KeyboardStageRGBA
    var accent: KeyboardStageRGBA
    var glow: KeyboardStageRGBA
    var legend: KeyboardStageRGBA
    var borderStrength: Float

    init(
        fill: KeyboardStageRGBA,
        accent: KeyboardStageRGBA,
        glow: KeyboardStageRGBA? = nil,
        legend: KeyboardStageRGBA,
        borderStrength: Float
    ) {
        self.fill = fill
        self.accent = accent
        self.glow = glow ?? accent
        self.legend = legend
        self.borderStrength = borderStrength
    }
}

struct KeyboardStagePalette: Equatable, Sendable {
    let displayMode: KeyboardStageDisplayMode

    var backgroundTop: KeyboardStageRGBA {
        switch displayMode.appearance {
        case .light:
            KeyboardStageRGBA(0.969, 0.965, 0.965)
        case .dark:
            KeyboardStageRGBA(0.10, 0.11, 0.14)
        }
    }

    var backgroundBottom: KeyboardStageRGBA {
        switch displayMode.appearance {
        case .light:
            KeyboardStageRGBA(0.957, 0.949, 0.949)
        case .dark:
            KeyboardStageRGBA(0.055, 0.06, 0.08)
        }
    }

    func style(for role: KeyboardStageKeyRole) -> KeyboardStageSurfaceStyle {
        let style = switch displayMode.appearance {
        case .light:
            lightStyle(for: role)
        case .dark:
            (displayMode.backlit ? backlitStyle(for: role) : nil) ?? darkStyle(for: role)
        }

        guard displayMode.increaseContrast else { return style }
        var contrasted = style
        contrasted.borderStrength = min(1, style.borderStrength + 0.3)
        contrasted.legend = displayMode.appearance == .light
            ? KeyboardStageRGBA(0.06, 0.065, 0.075)
            : KeyboardStageRGBA(1, 1, 1)
        return contrasted
    }

    /// A key's look, with its own color when it carries one.
    func style(for key: KeyboardStageKey) -> KeyboardStageSurfaceStyle {
        var resolved = style(for: key.role, interactionLevel: key.interactionLevel)
        guard let tint = key.tint else { return resolved }
        let level = min(1, max(0, key.interactionLevel))
        let rest = KeyboardStageSurfaceStyle(
            fill: tint,
            accent: tint.interpolated(to: KeyboardStageRGBA(1, 1, 1), progress: 0.25),
            legend: tint.luminance > 0.6 ? KeyboardStageRGBA(0.06, 0.065, 0.075) : KeyboardStageRGBA(1, 1, 1),
            borderStrength: resolved.borderStrength
        )
        resolved.fill = rest.fill.interpolated(to: KeyboardStageRGBA(0.010, 0.022, 0.048), progress: 0.16 * level)
        resolved.accent = rest.accent.interpolated(to: resolved.accent, progress: level)
        resolved.glow = rest.glow.interpolated(to: resolved.glow, progress: level)
        resolved.legend = rest.legend
        return resolved
    }

    /// Resolves a physical press without changing the key's instructional role.
    /// Neutral keys use KeyPath blue, while lesson keys keep their existing
    /// role hue. The Metal renderer reveals this lit face with the cinematic
    /// exposure; the native fallback consumes the same settled style directly.
    func style(
        for role: KeyboardStageKeyRole,
        interactionLevel: Float
    ) -> KeyboardStageSurfaceStyle {
        let level = min(1, max(0, interactionLevel))
        var resolved = style(for: role)
        guard level > 0 else { return resolved }

        let pressColor: KeyboardStageRGBA = switch role {
        case .standard, .modifier, .dimmed, .deck:
            KeyboardStageRGBA(0.145, 0.498, 0.996)
        case .recommended, .escape, .hyper, .launcher, .installed, .next, .done:
            resolved.glow
        }

        // Travel and lighting carry the pressed state; the accent moves to
        // the rim, halo, and legend. The face keeps its own material with a
        // shallow shadow-side darkening instead of repainting into an accent
        // slab that flattens the cap.
        resolved.fill = resolved.fill.interpolated(
            to: KeyboardStageRGBA(0.010, 0.022, 0.048),
            progress: 0.16 * level
        )
        resolved.accent = resolved.accent.interpolated(
            to: pressColor,
            progress: level
        )
        resolved.glow = resolved.glow.interpolated(
            to: pressColor,
            progress: level
        )
        // Interpolating dark text to white while the key also changes color
        // creates a low-contrast valley during release. Pick the accessible
        // aperture color for the resolved face at every sampled frame.
        let darkLegend = KeyboardStageRGBA(0.005, 0.007, 0.012)
        let lightLegend = KeyboardStageRGBA(1, 1, 1)
        resolved.legend = resolved.fill.contrastRatio(with: lightLegend)
            >= resolved.fill.contrastRatio(with: darkLegend)
            ? lightLegend
            : darkLegend
        let minimumPressedBorder: Float = displayMode.differentiateWithoutColor ? 1 : 0.78
        resolved.borderStrength = max(
            resolved.borderStrength,
            minimumPressedBorder * level
        )
        return resolved
    }

    private func lightStyle(for role: KeyboardStageKeyRole) -> KeyboardStageSurfaceStyle {
        switch role {
        case .deck:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.965, 0.961, 0.957),
                accent: KeyboardStageRGBA(0.60, 0.585, 0.57),
                legend: KeyboardStageRGBA(0.337, 0.333, 0.329),
                borderStrength: 0.48
            )
        case .standard:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.933, 0.929, 0.921),
                accent: KeyboardStageRGBA(0.56, 0.545, 0.53),
                legend: KeyboardStageRGBA(0.337, 0.333, 0.329),
                borderStrength: 0.52
            )
        case .modifier:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.937, 0.933, 0.925),
                accent: KeyboardStageRGBA(0.56, 0.545, 0.53),
                legend: KeyboardStageRGBA(0.337, 0.333, 0.329),
                borderStrength: 0.54
            )
        case .next:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.600, 0.790, 1.000),
                accent: KeyboardStageRGBA(0.000, 0.478, 1.000),
                glow: KeyboardStageRGBA(0.100, 0.540, 1.000),
                legend: KeyboardStageRGBA(0.020, 0.180, 0.420),
                borderStrength: 0.9
            )
        case .done:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.740, 0.910, 0.780),
                accent: KeyboardStageRGBA(0.160, 0.640, 0.300),
                glow: KeyboardStageRGBA(0.200, 0.780, 0.350),
                legend: KeyboardStageRGBA(0.050, 0.300, 0.120),
                borderStrength: 0.7
            )
        case .recommended:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.910, 0.918, 0.922),
                accent: KeyboardStageRGBA(0.439, 0.561, 0.631),
                glow: KeyboardStageRGBA(0.263, 0.655, 0.902),
                legend: KeyboardStageRGBA(0.285, 0.337, 0.369),
                borderStrength: 0.62
            )
        case .escape:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.900, 0.914, 0.922),
                accent: KeyboardStageRGBA(0.38, 0.50, 0.57),
                glow: KeyboardStageRGBA(0.263, 0.655, 0.902),
                legend: KeyboardStageRGBA(0.268, 0.326, 0.360),
                borderStrength: 0.78
            )
        case .hyper:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.906, 0.914, 0.925),
                accent: KeyboardStageRGBA(0.455, 0.549, 0.663),
                glow: KeyboardStageRGBA(0.302, 0.518, 0.847),
                legend: KeyboardStageRGBA(0.278, 0.326, 0.386),
                borderStrength: 0.68
            )
        case .launcher:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.905, 0.921, 0.923),
                accent: KeyboardStageRGBA(0.404, 0.60, 0.647),
                glow: KeyboardStageRGBA(0.263, 0.655, 0.902),
                legend: KeyboardStageRGBA(0.251, 0.345, 0.365),
                borderStrength: 0.64
            )
        case .installed:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.906, 0.918, 0.923),
                accent: KeyboardStageRGBA(0.404, 0.576, 0.647),
                glow: KeyboardStageRGBA(0.263, 0.655, 0.902),
                legend: KeyboardStageRGBA(0.265, 0.345, 0.377),
                borderStrength: 0.60
            )
        case .dimmed:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.933, 0.929, 0.921),
                accent: KeyboardStageRGBA(0.55, 0.54, 0.52),
                legend: KeyboardStageRGBA(0.294, 0.29, 0.286),
                borderStrength: 0.46
            )
        }
    }

    /// The backlight's own color: the neutral white of a MacBook's LEDs.
    static let backlight = KeyboardStageRGBA(1.0, 0.975, 0.94)

    /// A MacBook in the dark: every plain key is the same matte black with a
    /// white legend, and the light around it is the backlight's. Roles that
    /// carry a meaning keep their dark look.
    private func backlitStyle(for role: KeyboardStageKeyRole) -> KeyboardStageSurfaceStyle? {
        switch role {
        case .deck:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.085, 0.087, 0.092),
                accent: KeyboardStageRGBA(0.24, 0.245, 0.26),
                legend: KeyboardStageRGBA(0.96, 0.96, 0.96),
                borderStrength: 0.22
            )
        case .standard, .modifier:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.030, 0.031, 0.034),
                accent: KeyboardStageRGBA(0.20, 0.205, 0.22),
                glow: Self.backlight,
                // Above 1 on purpose: the legend is the light source, so it
                // carries enough excess to bloom a little.
                legend: KeyboardStageRGBA(1.16, 1.15, 1.12),
                borderStrength: 0.10
            )
        case .dimmed:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.030, 0.031, 0.034),
                accent: KeyboardStageRGBA(0.16, 0.165, 0.18),
                glow: Self.backlight,
                legend: KeyboardStageRGBA(0.62, 0.62, 0.62),
                borderStrength: 0.06
            )
        default:
            nil
        }
    }

    private func darkStyle(for role: KeyboardStageKeyRole) -> KeyboardStageSurfaceStyle {
        switch role {
        case .deck:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.075, 0.08, 0.10),
                accent: KeyboardStageRGBA(0.30, 0.34, 0.43),
                legend: KeyboardStageRGBA(0.88, 0.93, 1),
                borderStrength: 0.26
            )
        case .standard:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.13, 0.14, 0.17),
                accent: KeyboardStageRGBA(0.48, 0.58, 0.72),
                legend: KeyboardStageRGBA(0.88, 0.93, 1),
                borderStrength: 0.18
            )
        case .modifier:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.20, 0.24, 0.31),
                accent: KeyboardStageRGBA(0.46, 0.57, 0.74),
                legend: KeyboardStageRGBA(0.91, 0.94, 1),
                borderStrength: 0.3
            )
        case .next:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.080, 0.230, 0.440),
                accent: KeyboardStageRGBA(0.250, 0.600, 1.000),
                glow: KeyboardStageRGBA(0.200, 0.560, 1.000),
                legend: KeyboardStageRGBA(0.960, 0.985, 1.000),
                borderStrength: 0.9
            )
        case .done:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.080, 0.230, 0.140),
                accent: KeyboardStageRGBA(0.300, 0.780, 0.450),
                glow: KeyboardStageRGBA(0.240, 0.780, 0.400),
                legend: KeyboardStageRGBA(0.900, 1.000, 0.930),
                borderStrength: 0.7
            )
        case .recommended:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.115, 0.145, 0.190),
                accent: KeyboardStageRGBA(0.34, 0.66, 1),
                legend: KeyboardStageRGBA(0.94, 0.98, 1),
                borderStrength: 0.68
            )
        case .escape:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.095, 0.145, 0.205),
                accent: KeyboardStageRGBA(0.39, 0.76, 1),
                legend: KeyboardStageRGBA(0.96, 0.99, 1),
                borderStrength: 0.82
            )
        case .hyper:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.135, 0.125, 0.195),
                accent: KeyboardStageRGBA(0.70, 0.55, 1),
                legend: KeyboardStageRGBA(0.98, 0.97, 1),
                borderStrength: 0.76
            )
        case .launcher:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.095, 0.165, 0.175),
                accent: KeyboardStageRGBA(0.32, 0.83, 0.79),
                legend: KeyboardStageRGBA(0.94, 1, 0.99),
                borderStrength: 0.72
            )
        case .installed:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.105, 0.165, 0.145),
                accent: KeyboardStageRGBA(0.38, 0.81, 0.59),
                legend: KeyboardStageRGBA(0.95, 1, 0.97),
                borderStrength: 0.66
            )
        case .dimmed:
            KeyboardStageSurfaceStyle(
                fill: KeyboardStageRGBA(0.115, 0.12, 0.14),
                accent: KeyboardStageRGBA(0.35, 0.40, 0.48),
                legend: KeyboardStageRGBA(0.66, 0.69, 0.75),
                borderStrength: 0.1
            )
        }
    }
}
