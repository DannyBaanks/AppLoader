import SwiftUI
import UIKit
import iLoaderIOSCore

struct ActiveGuestLaunchSession: Identifiable {
    let id = UUID()
    let record: ContainerAppRecord
    let lcHomePath: String
    let guestBundlePath: String
    let guestDataPath: String
}

struct ContainerGuestRunnerView: View {
    let session: ActiveGuestLaunchSession
    let onClose: () -> Void
    let onErrorRecorded: (String) -> Void

    @State private var statusText: String = "Iniciando LiveProcess aislado…"
    @State private var runningPid: Int = 0
    @State private var runtimeError: String?
    @State private var sceneHandle: GuestSceneHandle?
    // Asa flotante: aparece 5 s al arrancar y luego se atenúa a un punto discreto.
    // Un toque abre el menú del host (cerrar). El invitado ocupa TODA la pantalla.
    @State private var handleDimmed = false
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

            // Asa flotante del host: 5 s visible al arrancar y luego queda como un
            // punto discreto en la esquina. Un toque abre el menú (cerrar invitado).
            // El invitado ocupa TODA la pantalla: esta es la única UI del host.
            hostHandle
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

    /// Asa minimalista: círculo material que se encoge y atenúa tras el arranque.
    private var hostHandle: some View {
        Button {
            showHostMenu = true
        } label: {
            Image(systemName: "circle.grid.2x2.fill")
                .font(.system(size: handleDimmed ? 9 : 14, weight: .semibold))
                .foregroundColor(.white.opacity(handleDimmed ? 0.55 : 0.95))
                .frame(width: handleDimmed ? 20 : 32, height: handleDimmed ? 20 : 32)
                .background(.ultraThinMaterial, in: Circle())
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Menú de AppLoader")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.top, handleDimmed ? 7 : 14)
        .padding(.trailing, handleDimmed ? 7 : 14)
        .animation(.easeOut(duration: 0.6), value: handleDimmed)
    }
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
