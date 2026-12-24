import SafariServices
import SwiftUI

// LiveContainer entrega su Web Clip a Safari con este MIME data URL.
// iOS muestra el mismo aviso de perfil descargado y lo instala desde Ajustes.
@MainActor
final class GuestShortcutInstaller: ObservableObject {
    struct Page: Identifiable { let id: URL }
    @Published var page: Page?
    @Published var error: String?

    func start(profile: Data) {
        let encoded = profile.base64EncodedString()
        guard let url = URL(string: "data:application/x-apple-aspen-config;base64," + encoded) else {
            error = "No se pudo preparar el acceso a Inicio."
            return
        }
        error = nil
        page = Page(id: url)
    }

    func stop() { page = nil }
}

struct GuestProfileBrowser: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

// Acción de la hoja de Compartir de AppLoader que entrega el Web Clip a Safari.
private final class AddGuestToHome: UIActivity {
    static let type = UIActivity.ActivityType("dev.isyco.apploader.addToHome")
    override class var activityCategory: UIActivity.Category { .action }
    override var activityType: UIActivity.ActivityType? { Self.type }
    override var activityTitle: String? { "Agregar a Inicio" }
    override var activityImage: UIImage? { UIImage(systemName: "plus.app") }
    override func canPerform(withActivityItems items: [Any]) -> Bool { true }
    override func perform() { activityDidFinish(true) }
}

struct GuestShareSheet: UIViewControllerRepresentable {
    let link: URL
    let finish: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: [link], applicationActivities: [AddGuestToHome()])
        sheet.completionWithItemsHandler = { type, completed, _, _ in
            finish(completed && type == AddGuestToHome.type)
        }
        return sheet
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
