import SwiftUI

struct ContentView: View {
    /// Kept in `@State`: the random seed must be thrown once, not every time the body runs.
    @State private var configuration = GlassConfiguration()

    var body: some View {
        GlassView(configuration: configuration)
            .accessibilityElement()
            .accessibilityLabel("Pieces of broken glass that show the text \(configuration.text)")
            .ignoresSafeArea()
            .overlay(alignment: .topTrailing) {
                Button { configuration.showsText.toggle() } label: {
                    RoundIcon(name: configuration.showsText ? "eye.slash" : "eye")
                }
                .buttonStyle(.plain)
                .opacity(0.6)
                .accessibilityLabel(configuration.showsText ? "Hide text" : "Show text")
                .padding()
            }
            .overlay(alignment: .bottomTrailing) { OptionsPanel(configuration: $configuration) }
            .background(.black)
    }
}

/// The look of the round buttons.
struct RoundIcon: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(.white.opacity(0.25), in: Circle())
            .contentShape(Circle())
    }
}

#Preview {
    ContentView()
}
