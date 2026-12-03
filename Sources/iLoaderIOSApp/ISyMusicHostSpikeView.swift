import SwiftUI
import WebKit
import iLoaderIOSCore

/// Spike Plan B (Compose rev.2 §M0/M2): hospeda la UI oficial de ISyMusic dentro de un WKWebView
/// de AppLoader en el mismo proceso nativo, evitando mixed content HTTPS->HTTP y suspensión en background.
///
/// Reglas de seguridad fail-closed:
/// - Allowlist estricta de origen y frame principal (`https://dannybaanks.github.io/ISyMusic`).
/// - Solo comandos sintéticos permitidos (`hello`, `ping`); sin `eval`, sin credenciales, sin acceso a biblioteca.
/// - Límite de payload 8 KB y esquema `isy-companion.v1`.
struct ISyMusicHostSpikeView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var bridge = ISyMusicHostBridge()
    @State private var showYouTubeAccount = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: ALSpacing.sm) {
                    ALTag(
                        text: bridge.acceptedCount > 0 ? "Bridge OK (\(bridge.acceptedCount))" : "Bridge listo",
                        tone: bridge.rejectedCount > 0 ? .attention : .neutral
                    )
                    Text(bridge.lastStatus)
                        .font(.caption)
                        .foregroundStyle(ALColor.textSecondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, ALSpacing.lg)
                .padding(.vertical, ALSpacing.sm)
                .background(ALColor.surface)

                Divider()

                ISyMusicWebViewRepresentable(bridge: bridge)
            }
            .navigationTitle("ISyMusic (Host Plan B)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cuenta YT") { showYouTubeAccount = true }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
            .sheet(isPresented: $showYouTubeAccount) {
                YouTubeAccountSignInSheet()
            }
        }
    }
}

/// Hoja opcional para iniciar sesión en la cuenta oficial de YouTube del usuario
/// compartiendo `WKWebsiteDataStore.default()`, sin exponer el bridge `isyCompanion`.
/// Así el reproductor IFrame oficial dentro de ISyMusic respeta el plan de la cuenta
/// (Premium sin anuncios o cuenta gratuita con anuncios).
private struct YouTubeAccountSignInSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            YouTubeAccountWebView()
                .navigationTitle("Cuenta de YouTube")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Listo") { dismiss() }
                    }
                }
        }
    }
}

private struct YouTubeAccountWebView: UIViewRepresentable {
    static let loginURL = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https://m.youtube.com/")!

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.load(URLRequest(url: Self.loginURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@MainActor
final class ISyMusicHostBridge: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let entryURL = URL(string: "https://dannybaanks.github.io/ISyMusic/")!
    static let handlerName = "isyCompanion"

    @Published var acceptedCount = 0
    @Published var rejectedCount = 0
    @Published var lastStatus = "Cargando ISyMusic HTTPS…"

    private let router = CompanionProviderV1Router()
    weak var webView: WKWebView?

    private func isAllowedHostURL(_ url: URL?) -> Bool {
        router.isAllowedOrigin(url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        lastStatus = isAllowedHostURL(webView.url) ? "Origen verificado (dannybaanks.github.io)" : "Origen externo (bridge bloqueado)"
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        // Permite navegar dentro de ISyMusic o abrir enlaces externos (p. ej. YouTube oficial) en el navegador del sistema.
        if navigationAction.targetFrame?.isMainFrame == true,
           let url = navigationAction.request.url,
           !isAllowedHostURL(url) {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.handlerName else { return }

        guard let dict = message.body as? [String: Any] else {
            rejectedCount += 1
            lastStatus = "Rechazado: payload no estructurado"
            return
        }

        let reply = router.handle(HostBridgeMessage(
            isMainFrame: message.frameInfo.isMainFrame,
            originURL: message.frameInfo.request.url,
            body: dict
        ))
        acceptedCount = router.acceptedCount
        rejectedCount = router.rejectedCount
        if reply.accepted {
            let op = (dict["op"] as? String) ?? "op"
            lastStatus = "OK \(op) (music-provider.v1)"
            if let externalURL = reply.openExternalURL {
                UIApplication.shared.open(externalURL)
            }
            dispatchToPage(reply.payload)
        } else {
            lastStatus = "Rechazado: \(router.lastErrorCode ?? "DENIED")"
            // Solo devolver error estructurado si el origen/frame estaba autorizado (evita fugas a terceros).
            if message.frameInfo.isMainFrame && router.isAllowedOrigin(message.frameInfo.request.url) {
                dispatchToPage(reply.payload)
            }
        }
    }

    private func dispatchToPage(_ payload: [String: Any]) {
        guard let webView,
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonStr = String(data: data, encoding: .utf8) else {
            return
        }
        // Entrega estructurada vía CustomEvent (sin eval arbitrario).
        let js = "window.dispatchEvent(new CustomEvent('isy-companion-reply',{detail:\(jsonStr)}));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }
}

private struct ISyMusicWebViewRepresentable: UIViewRepresentable {
    @ObservedObject var bridge: ISyMusicHostBridge

    func makeUIView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        controller.add(bridge, name: ISyMusicHostBridge.handlerName)

        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = bridge
        bridge.webView = webView
        webView.load(URLRequest(url: ISyMusicHostBridge.entryURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: ()) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: ISyMusicHostBridge.handlerName)
    }
}
