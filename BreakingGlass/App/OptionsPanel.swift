import SwiftUI

/// Everything that can be changed. The round button opens and closes it; the hammer breaks a new pane.
struct OptionsPanel: View {
    @Binding var configuration: GlassConfiguration
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            if isOpen {
                options.transition(.scale(scale: 0.85, anchor: .bottomTrailing).combined(with: .opacity))
            }
            HStack(spacing: 12) {
                Button { configuration.seed = .random(in: .min ... .max) } label: { RoundIcon(name: "hammer.fill") }
                    .accessibilityLabel("Break a new pane")
                    .opacity(0.6)
                Button {
                    withAnimation(.easeOut(duration: 0.22)) { isOpen.toggle() }
                } label: {
                    RoundIcon(name: isOpen ? "xmark" : "slider.horizontal.3")
                }
                .accessibilityLabel(isOpen ? "Close options" : "Open options")
                .opacity(isOpen ? 1 : 0.6)
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
        .padding()
    }

    private var options: some View {
        // In a low window the options scroll.
        ViewThatFits(in: .vertical) {
            page
            ScrollView { page }
        }
        .toggleStyle(.switch)
        .tint(configuration.theme.color)
        .font(.callout)
        .frame(width: 250)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .environment(\.colorScheme, .dark)
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Text in the glass", text: $configuration.text)
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(.white.opacity(0.14), in: Capsule())
            HStack {
                ForEach(GlassTheme.allCases) { theme in
                    swatch(theme)
                    if theme != GlassTheme.allCases.last { Spacer() }
                }
            }
            Toggle("Glue back together", isOn: $configuration.gluesBack)
            if configuration.gluesBack {
                slider("Return after", $configuration.rotations, 1...8) { $0.rounded() == 1 ? "1 rotation" : "\(Int($0.rounded())) rotations" }
                slider("Time to return", $configuration.returnTime, 2...12) { String(format: "%.1f s", $0) }
                slider("Wait before the break", $configuration.wait, 0.3...10) { String(format: "%.1f s", $0) }
                Toggle("Repeat forever", isOn: $configuration.repeats)
            }
            slider("Thickness", $configuration.thickness, 0.5...4) { String(format: "%.1f cm", $0) }
            slider("Pieces", $configuration.pieces, 30...90) { "\(Int($0.rounded()))" }
            slider("Empty center", $configuration.emptyCenter, 0.4...1.6)
            slider("Force of the hit", $configuration.force, 0.3...2)
            slider("Speed", $configuration.speed, 0...3)
            slider("Refraction", $configuration.refraction, 0...1.8)
            slider("Rainbow", $configuration.rainbow, 0...6)
            slider("Reflections", $configuration.reflections, 0...3)
            slider("Moving light", $configuration.light, 0...2.5)
            slider("Rough breaks", $configuration.rough, 0...1)
            slider("Chips and scratches", $configuration.wear, 0...2)
            slider("Light through the glass", $configuration.beams, 0...2.5)
            slider("Dust", $configuration.dust, 0...3)
            slider("Depth blur", $configuration.blur, 0...2)
            slider("Glow", $configuration.glow, 0...3)
            Toggle("Small splinters", isOn: $configuration.showsSplinters)
        }
        .padding(16)
    }

    private func swatch(_ theme: GlassTheme) -> some View {
        let isChosen = configuration.theme == theme
        return Button { configuration.theme = theme } label: {
            Circle()
                .fill(theme.color.gradient)
                .frame(width: 28, height: 28)
                .overlay(Circle().strokeBorder(.white, lineWidth: isChosen ? 2.5 : 0))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.rawValue.capitalized)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func slider(_ name: String, _ value: Binding<Float>, _ range: ClosedRange<Float>,
                        label: (Float) -> String = { "\(Int(($0 * 100).rounded())) %" }) -> some View {
        let text = label(value.wrappedValue)
        return VStack(spacing: 2) {
            HStack {
                Text(name)
                Spacer()
                Text(text).monospacedDigit().foregroundStyle(.white.opacity(0.7))
            }
            .font(.footnote)
            .accessibilityHidden(true)
            Slider(value: value, in: range)
                .accessibilityLabel(name)
                .accessibilityValue(text)
        }
    }
}

private extension GlassTheme {
    /// For the buttons only.
    var color: Color {
        let c = studio.rimLight
        return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }
}
