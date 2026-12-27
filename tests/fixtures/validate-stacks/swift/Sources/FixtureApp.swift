import SwiftUI

@main
struct FixtureApp: App {
    var body: some Scene {
        WindowGroup {
            Text(Greeting(name: "fixture").text)
        }
    }
}
