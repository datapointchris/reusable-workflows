/// What the fixture test checks. It uses no Apple-only framework, so the
/// package builds and tests on Linux as on macOS.
public struct Greeting: Sendable {
    public let name: String

    public init(name: String) {
        self.name = name
    }

    public var text: String {
        "Hello, \(name)"
    }
}
