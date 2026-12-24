import Network
import SafariServices
import SwiftUI
import iLoaderIOSCore

// SFSafariViewController solo acepta http(s): con una URL `data:` lanza una excepción y cierra la app.
// Un servidor que solo escucha en 127.0.0.1 y vive mientras la hoja está abierta le entrega el perfil.
@MainActor
final class GuestShortcutInstaller: ObservableObject {
    struct Page: Identifiable { let id: URL }
    @Published var page: Page?
    @Published var error: String?
    @Published private(set) var delivered = false
    private var listener: NWListener?

    func start(profile: Data) {
        stop()
        error = nil
        delivered = false
        let path = "/" + UUID().uuidString + ".mobileconfig"
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] conn in
                conn.start(queue: .main)
                conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                    guard let data else { return conn.cancel() }
                    let reply = GuestShortcut.httpResponse(to: data, path: path, profile: profile)
                    conn.send(content: reply, completion: .contentProcessed { _ in
                        conn.cancel()
                        if reply.count > profile.count { Task { @MainActor in self?.delivered = true } }
                    })
                }
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        guard self.page == nil, let port = listener.port?.rawValue,
                              let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { return }
                        self.page = Page(id: url)
                    case .failed:
                        self.stop()
                        self.error = "No se pudo preparar el acceso a Inicio. Inténtalo de nuevo."
                    default:
                        break
                    }
                }
            }
            self.listener = listener
            listener.start(queue: .main)
        } catch {
            self.error = "No se pudo preparar el acceso a Inicio. Inténtalo de nuevo."
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        page = nil
    }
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
