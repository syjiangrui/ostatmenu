import AppKit

@main
struct Entry {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = Controller()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
