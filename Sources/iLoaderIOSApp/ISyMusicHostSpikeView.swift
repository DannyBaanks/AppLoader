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
                ToolbarItem(placement: .confirmationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
        }
    }
}

@MainActor
final class ISyMusicHostBridge: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let entryURL = URL(string: "https://dannybaanks.github.io/ISyMusic/")!
    static let handlerName = "isyCompanion"

    @Published var acceptedCount = 0
    @Published var rejectedCount = 0
    @Published var lastStatus = "Cargando ISyMusic HTTPS…"

    weak var webView: WKWebView?

    private func isAllowedHostURL(_ url: URL?) -> Bool {
        guard let url,
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "dannybaanks.github.io",
              url.path.hasPrefix("/ISyMusic") else {
            return false
        }
        return true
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

        // 1. Fail-closed: solo mainFrame y origen exacto de ISyMusic
        guard message.frameInfo.isMainFrame,
              isAllowedHostURL(message.frameInfo.request.url) else {
            rejectedCount += 1
            lastStatus = "Rechazado: origen/frame no autorizado"
            return
        }

        // 2. Validar dict y límite de tamaño
        guard let dict = message.body as? [String: Any],
              let rawData = try? JSONSerialization.data(withJSONObject: dict),
              rawData.count <= CompanionTunnelConstants.maxBodyBytes else {
            rejectedCount += 1
            lastStatus = "Rechazado: payload inválido o > 8 KB"
            return
        }

        guard let reqId = dict["id"] as? String, !reqId.isEmpty, reqId.count <= 64,
              let schema = dict["schema"] as? String, schema == CompanionTunnelConstants.schema,
              let op = dict["op"] as? String else {
            rejectedCount += 1
            lastStatus = "Rechazado: schema o comando inválido"
            return
        }

        let response: [String: Any]
        switch op {
        case "hello", "ping":
            let seq = (dict["seq"] as? Int) ?? 0
            acceptedCount += 1
            lastStatus = "OK \(op) #\(seq) en mismo proceso"
            response = [
                "id": reqId,
                "ok": true,
                "schema": CompanionTunnelConstants.schema,
                "transport": "wkwebview-host",
                "app": "AppLoader",
                "op": op,
                "seq": seq,
                "pong_ms": Int64(Date().timeIntervalSince1970 * 1000),
                "synthetic": true,
                "capabilities": [
                    "synthetic_ping": true,
                    "youtube_provider": false,
                ],
            ]
        default:
            rejectedCount += 1
            lastStatus = "Rechazado: op no permitida (\(op))"
            response = [
                "id": reqId,
                "ok": false,
                "schema": CompanionTunnelConstants.schema,
                "error": "UNKNOWN_OP",
                "message": "Operación no permitida",
            ]
        }

        dispatchToPage(response)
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
