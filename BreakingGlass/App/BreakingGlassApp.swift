import SwiftUI

@main
struct BreakingGlassApp: App {
    var body: some Scene {
        WindowGroup {
            #if os(macOS)
            ContentView().frame(minWidth: 420, minHeight: 420)
            #else
            ContentView()
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
            #endif
        }
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1200, height: 820)
        #endif
    }
}
