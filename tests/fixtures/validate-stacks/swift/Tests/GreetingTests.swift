import Testing

@testable import Fixture

@Test func greetingNamesThePerson() {
    #expect(Greeting(name: "Ada").text == "Hello, Ada")
}
