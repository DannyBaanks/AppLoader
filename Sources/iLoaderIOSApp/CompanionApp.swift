import SwiftUI
import iLoaderIOSCore

struct CompanionApp: App {
    @StateObject private var model = CompanionModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            CompanionRootView(model: model)
                .onOpenURL { model.open($0) }
                .onChange(of: scenePhase) { if $0 == .active { model.forgetDead() } }
        }
    }
}
