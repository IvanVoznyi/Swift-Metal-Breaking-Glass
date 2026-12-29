import simd

enum GlassTheme: String, CaseIterable, Identifiable {
    case midnight, emerald, ember, crystal

    var id: Self { self }

    var studio: StudioColors {
        switch self {
        case .midnight:
            StudioColors(ambient: [0.0018, 0.0042, 0.0110], glow: [0.0050, 0.0200, 0.0580], keyLight: [0.86, 0.95, 1.0], rimLight: [0.22, 0.52, 1.0])
        case .emerald:
            StudioColors(ambient: [0.0012, 0.0062, 0.0050], glow: [0.0035, 0.0310, 0.0230], keyLight: [0.92, 1.0, 0.96], rimLight: [0.16, 0.95, 0.62])
        case .ember:
            StudioColors(ambient: [0.0080, 0.0034, 0.0022], glow: [0.0500, 0.0155, 0.0050], keyLight: [1.0, 0.94, 0.86], rimLight: [1.0, 0.42, 0.14])
        case .crystal:
            StudioColors(ambient: [0.0042, 0.0045, 0.0052], glow: [0.0240, 0.0260, 0.0300], keyLight: [1.0, 1.0, 1.0], rimLight: [0.80, 0.88, 1.0])
        }
    }

    /// Iron in the glass swallows red first: that is why thick edges look green or blue.
    var absorption: SIMD3<Float> {
        switch self {
        case .midnight: [0.62, 0.20, 0.08]
        case .emerald: [0.70, 0.10, 0.32]
        case .ember: [0.08, 0.32, 0.66]
        case .crystal: [0.20, 0.13, 0.11]
        }
    }

    var textColor: SIMD3<Float> {
        switch self {
        case .midnight: [0.90, 0.97, 1.0]
        case .emerald: [0.92, 1.0, 0.96]
        case .ember: [1.0, 0.95, 0.88]
        case .crystal: [1.0, 1.0, 1.0]
        }
    }
}
