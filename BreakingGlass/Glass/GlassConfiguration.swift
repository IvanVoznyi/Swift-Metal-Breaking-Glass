/// Everything the user can change.
struct GlassConfiguration: Equatable {
    var text = "Hello World"
    var showsText = true
    var theme = GlassTheme.midnight

    // These cut a new pane.
    var pieces: Float = 58
    var thickness: Float = 2            // centimetres
    var emptyCenter: Float = 1
    var showsSplinters = false

    /// The glass comes together again after this many rotations.
    var gluesBack = true
    var rotations: Float = 2
    /// How long the way home takes, seconds.
    var returnTime: Float = 7
    /// How long the glass stays whole before it breaks, seconds.
    var wait: Float = 1.5
    /// Breaks and comes together without an end. Off: once, then the glass stays whole.
    var repeats = true

    /// Of the next hit.
    var force: Float = 1
    var speed: Float = 1
    var refraction: Float = 1           // 1 = real glass
    var rainbow: Float = 1              // 1 = real window glass
    var reflections: Float = 1          // 1 = real glass
    var light: Float = 1                // the travelling lamp
    var dust: Float = 1
    var rough: Float = 1                // how frosted the broken sides are
    var wear: Float = 1                 // chips and scratches
    var beams: Float = 1                // light and shadows in the dusty air under the pieces
    var blur: Float = 1
    var glow: Float = 1

    /// The dice of the cracks and of the flight.
    var seed = UInt64.random(in: .min ... .max)
}
