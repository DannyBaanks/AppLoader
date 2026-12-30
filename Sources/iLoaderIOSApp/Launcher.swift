import SwiftUI
import iLoaderIOSCore

/// El mismo programa sirve para las dos apps: el Bundle ID decide cuál es.
@main
@MainActor
enum Launcher {
    static func main() {
        if Companion.isCompanion(bundleId: Bundle.main.bundleIdentifier) {
            CompanionApp.main()
        } else {
            iLoaderIOSApp.main()
        }
    }
}
