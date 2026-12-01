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

    var body: some View {
        VStack(spacing: 0) {
            // Barra de control del host (siempre accesible para cerrar el proceso invitado)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.record.appName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(runningPid > 0 ? "Contenedor · LiveProcess PID \(runningPid)" : statusText)
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.white.opacity(0.75))
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    sceneHandle?.terminate()
                    onClose()
                } label: {
                    Label("Cerrar", systemImage: "xmark.circle.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.92))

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
        }
        .background(Color.black.ignoresSafeArea())
        .onDisappear {
            sceneHandle?.terminate()
            sceneHandle = nil
        }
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
