import SwiftUI

@main
struct IconHunterApp: App {
    @State private var store = IconStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
        }
    }
}
