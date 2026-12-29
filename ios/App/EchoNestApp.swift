import SwiftUI
import EchoNestUI

@main
struct EchoNestApp: App {
    init() {
        // 语言覆盖写进 AppleLanguages（下次启动生效）。选「跟随系统」时
        // 必须把之前写过的覆盖删掉，否则改回系统语言后界面仍停在旧语言。
        let defaults = UserDefaults.standard
        let language = defaults.string(forKey: "echonest.language") ?? "system"
        if language == "system" || language.isEmpty {
            if defaults.object(forKey: "AppleLanguages") != nil {
                defaults.removeObject(forKey: "AppleLanguages")
            }
        } else {
            let current = defaults.stringArray(forKey: "AppleLanguages") ?? []
            if current != [language] {
                defaults.set([language], forKey: "AppleLanguages")
            }
        }
    }
    var body: some Scene {
        WindowGroup { RootView() }
    }
}
