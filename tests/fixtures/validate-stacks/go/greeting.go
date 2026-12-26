package validatestacks

// Greeting is what the fixture test checks. It calls nothing in the standard
// library. govulncheck reports only the advisories that code reaches, so the go
// job passes whatever advisories the pinned Go release carries.
func Greeting() string { return "hello" }
