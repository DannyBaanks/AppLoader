import SwiftUI
import UIKit
import iLoaderIOSCore

struct ActiveGuestLaunchSession: Identifiable {
    let id = UUID()
    var showsHostMenu: Bool = true
    var pid: Int = 0
    var failed = false
    let record: ContainerAppRecord
    let lcHomePath: String
    let guestBundlePath: String
    let guestDataPath: String

    /// iOS puede matar al invitado con AppLoader en segundo plano; entonces hay que abrirlo de nuevo.
    var isRunning: Bool { !failed && (pid == 0 || getpgid(pid_t(pid)) > 0) }
}

struct ContainerGuestRunnerView: View {
    let session: ActiveGuestLaunchSession
    let bundleURL: URL
    let onClose: () -> Void
    let onStarted: (Int) -> Void
    let onErrorRecorded: (String) -> Void

    @State private var statusText: String = "Iniciando LiveProcess aislado…"
    @State private var runningPid: Int = 0
    @State private var runtimeError: String?
    @State private var sceneHandle: GuestSceneHandle?
    // El botón se atenúa tras 5 s sin mover ni reducir el área táctil.
    // Un toque abre el menú del host (cerrar). El invitado ocupa TODA la pantalla.
    @State private var handleDimmed = false
    @State private var showSplash = true
    @State private var showHostMenu = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            GuestSceneRepresentable(
                session: session,
                onHandleReady: { handle in
                    self.sceneHandle = handle
                },
                onEvent: { event in
                    switch event {
                    case .started(let pid, let msg):
                        self.runningPid = pid
                        self.statusText = msg
                        onStarted(pid)
                        // El invitado tarda un momento en dibujar su primer cuadro.
                        withAnimation(.easeOut(duration: 0.2).delay(0.4)) { showSplash = false }
                    case .error(let msg):
                        self.runtimeError = msg
                        self.statusText = "Error de ejecución"
                        onErrorRecorded(msg)
                    case .exited(let msg):
                        self.statusText = msg
                        self.runningPid = 0
                        onClose()
                    }
                }
            )
            .ignoresSafeArea()

            if showSplash && runtimeError == nil {
                GuestSplash(app: session.record, bundleURL: bundleURL)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            if let err = runtimeError {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text("No se pudo ejecutar en Contenedor")
                        .font(.headline)
                        .foregroundColor(.white)
                    Text(err)
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button("Volver a AppLoader") {
                        sceneHandle?.terminate()
                        onClose()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(24)
            }
        }
        .overlay(alignment: .topTrailing) {
            if session.showsHostMenu {
                HostMenuButton(isPresented: $showHostMenu)
                    .frame(width: 48, height: 48)
                    .opacity(handleDimmed ? 0.7 : 1)
                    .animation(.easeOut(duration: 0.6), value: handleDimmed)
                    .padding([.top, .trailing], 6)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .confirmationDialog(
            session.record.appName,
            isPresented: $showHostMenu,
            titleVisibility: .visible
        ) {
            Button("Cerrar y volver a AppLoader", role: .destructive) {
                sceneHandle?.terminate()
                onClose()
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(runningPid > 0
                 ? "Corriendo en LiveProcess (PID \(runningPid))"
                 : statusText)
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                handleDimmed = true
            }
        }
        .onDisappear {
            sceneHandle?.terminate()
            sceneHandle = nil
        }
    }
}

/// El botón tiene una vista propia sobre la escena remota. Solo el fondo
/// circular lleva margen interior para que toda la superficie reciba toques.
private struct HostMenuButton: UIViewRepresentable {
    @Binding var isPresented: Bool

    func makeUIView(context: Context) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "circle.grid.2x2.fill")
        config.preferredSymbolConfigurationForImage = .init(pointSize: 17, weight: .semibold)
        config.baseForegroundColor = .white
        config.contentInsets = .zero
        config.background.backgroundColor = .black.withAlphaComponent(0.75)
        config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 7, leading: 7, bottom: 7, trailing: 7)
        config.cornerStyle = .capsule
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in
            isPresented = true
        })
        button.accessibilityLabel = "Menú de AppLoader"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {}
}

private struct GuestSceneRepresentable: UIViewControllerRepresentable {
    let session: ActiveGuestLaunchSession
    let onHandleReady: (GuestSceneHandle) -> Void
    let onEvent: (GuestSceneEvent) -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        if let created = ContainerHostBridge.createGuestSceneController(
            guestFolderName: session.record.bundleFolderName,
            dataUUID: session.record.dataUUID,
            lcHomePath: session.lcHomePath,
            guestBundlePath: session.guestBundlePath,
            guestDataPath: session.guestDataPath,
            jitlessEnabled: true,
            onEvent: onEvent
        ) {
            DispatchQueue.main.async {
                onHandleReady(created.handle)
            }
            return created.controller
        }
        let fallback = UIViewController()
        fallback.view.backgroundColor = .black
        return fallback
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
