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
    // El botón se atenúa tras 5 s sin mover ni reducir el área táctil.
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
        }
        .overlay(alignment: .topTrailing) {
            hostHandle.padding([.top, .trailing], 6)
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

    private var hostHandle: some View {
        Button {
            showHostMenu = true
        } label: {
            Image(systemName: "circle.grid.2x2.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 34, height: 34)
                .background(.black.opacity(0.75), in: Circle())
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .opacity(handleDimmed ? 0.7 : 1)
                .animation(.easeOut(duration: 0.6), value: handleDimmed)
                // El margen transparente también responde, incluso con .plain.
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Menú de AppLoader")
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
