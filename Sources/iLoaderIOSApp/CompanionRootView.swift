import SwiftUI
import iLoaderIOSCore

struct CompanionRootView: View {
    @ObservedObject var model: CompanionModel

    var body: some View {
        if let id = model.active {
            CompanionGuestView(model: model, id: id)
                .id(model.processes[id]?.launch ?? id)
        } else {
            CompanionHomeView(model: model)
        }
    }
}
