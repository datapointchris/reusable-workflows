/// What the fixture's one screen shows, and what its test checks.
struct Greeting {
    let name: String

    var text: String {
        "Hello, \(name)"
    }
}
