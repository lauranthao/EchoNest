import SwiftUI
import EchoNestUI

@main
struct EchoNestApp: App {
    init() {
        let language = UserDefaults.standard.string(forKey: "echonest.language") ?? "system"
        if language != "system" {
            UserDefaults.standard.set([language], forKey: "AppleLanguages")
        }
    }
    var body: some Scene {
        WindowGroup { RootView() }
    }
}
