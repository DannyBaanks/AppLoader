import SwiftUI
import UIKit
import iLoaderIOSCore

/// La app contenida que está en pantalla. Su proceso puede vivir antes y después de esta sesión.
struct ActiveGuestLaunchSession: Identifiable {
    /// El arranque del proceso: reabrir una app viva conserva el mismo `id`.
    let id: UUID
    let guest: UUID
    let record: ContainerAppRecord
    var showsHostMenu: Bool
    var error: String?
}

struct ContainerGuestRunnerView: View {
    let session: ActiveGuestLaunchSession
    let controller: UIViewController?
    let pid: Int?
    let bundleURL: URL
    /// Otras apps abiertas, para saltar a ellas sin pasar por la biblioteca.
    let others: [ContainerAppRecord]
    let onSwitch: (ContainerAppRecord) -> Void
    /// Vuelve a la biblioteca; la app sigue abierta.
    let onHide: () -> Void
    /// Termina el proceso de la app.
    let onClose: () -> Void

    // El botón se atenúa tras 5 s sin mover ni reducir el área táctil.
    // Un toque abre el menú del host. El invitado ocupa TODA la pantalla.
    @State private var handleDimmed = false
    @State private var showSplash: Bool
    @State private var showHostMenu = false
    // Arriba taparía los botones de la barra de casi cualquier app: empieza a media altura.
    @AppStorage("hostMenuOnLeft") private var handleOnLeft = false
    @AppStorage("hostMenuHeight") private var handleHeight = 0.5
    @State private var handleDrag = CGSize.zero
    private static let handleSize: CGFloat = 48

    init(session: ActiveGuestLaunchSession, controller: UIViewController?, pid: Int?, bundleURL: URL,
         others: [ContainerAppRecord], onSwitch: @escaping (ContainerAppRecord) -> Void,
         onHide: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.session = session
        self.controller = controller
        self.pid = pid
        self.bundleURL = bundleURL
        self.others = others
        self.onSwitch = onSwitch
        self.onHide = onHide
        self.onClose = onClose
        // Si ya vivía no hay nada que cargar.
        _showSplash = State(initialValue: pid == nil)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let controller {
                GuestSceneRepresentable(controller: controller)
                    .ignoresSafeArea()
            }

            if showSplash && session.error == nil {
                GuestSplash(app: session.record, bundleURL: bundleURL)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            if let err = session.error {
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
                    Button("Volver a AppLoader", action: onHide)
                    .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(24)
            }
        }
        .overlay {
            if session.showsHostMenu {
                GeometryReader { area in
                    HostMenuButton(isPresented: $showHostMenu, drag: $handleDrag) { place(handleAt($0, in: area.size), in: area.size) }
                        .frame(width: Self.handleSize, height: Self.handleSize)
                        .opacity(handleDimmed ? 0.7 : 1)
                        .animation(.easeOut(duration: 0.6), value: handleDimmed)
                        .position(handleAt(handleDrag, in: area.size))
                }
                // El teclado no lo empuja ni cambia la altura guardada.
                .ignoresSafeArea(.keyboard)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .confirmationDialog(
            session.record.appName,
            isPresented: $showHostMenu,
            titleVisibility: .visible
        ) {
            ForEach(others) { app in
                Button("Ir a \(app.appName)") { onSwitch(app) }
            }
            Button("Volver a AppLoader", action: onHide)
            Button("Cerrar \(session.record.appName)", role: .destructive, action: onClose)
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(pid.map { "Si vuelves a AppLoader, sigue abierta (PID \(String($0)))." } ?? "Todavía está abriendo.")
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                handleDimmed = true
            }
        }
        .onChange(of: pid) { pid in
            // El invitado tarda un momento en dibujar su primer cuadro.
            if pid != nil { withAnimation(.easeOut(duration: 0.2).delay(0.4)) { showSplash = false } }
        }
    }
}

extension ContainerGuestRunnerView {
    /// Centro del botón: donde quedó guardado más lo que lleva arrastrado, sin salir de la pantalla.
    private func handleAt(_ drag: CGSize, in area: CGSize) -> CGPoint {
        let half = Self.handleSize / 2
        let x = (handleOnLeft ? half : area.width - half) + drag.width
        let y = handleHeight * area.height + drag.height
        return CGPoint(x: min(max(x, half), max(half, area.width - half)),
                       y: min(max(y, half), max(half, area.height - half)))
    }

    /// Al soltarlo se pega al borde más cercano y recuerda la altura.
    private func place(_ point: CGPoint, in area: CGSize) {
        guard area.width > 0, area.height > 0 else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            handleOnLeft = point.x < area.width / 2
            handleHeight = point.y / area.height
            handleDrag = .zero
        }
    }
}

/// El botón tiene una vista propia sobre la escena remota. Solo el fondo
/// circular lleva margen interior para que toda la superficie reciba toques.
private struct HostMenuButton: UIViewRepresentable {
    @Binding var isPresented: Bool
    @Binding var drag: CGSize
    let onDrop: (CGSize) -> Void

    final class Coordinator: NSObject {
        var parent: HostMenuButton
        init(_ parent: HostMenuButton) { self.parent = parent }

        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            // En coordenadas de la ventana: el propio botón se mueve bajo el dedo.
            let moved = gesture.translation(in: nil)
            let offset = CGSize(width: moved.x, height: moved.y)
            switch gesture.state {
            case .began, .changed: parent.drag = offset
            case .ended: parent.onDrop(offset)
            case .cancelled, .failed: parent.drag = .zero
            default: break
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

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
        button.accessibilityHint = "Arrástralo para moverlo"
        button.addGestureRecognizer(UIPanGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.pan)))
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) { context.coordinator.parent = self }
}

private struct GuestSceneRepresentable: UIViewControllerRepresentable {
    let controller: UIViewController

    func makeUIViewController(context: Context) -> GuestStageController {
        GuestStageController(guest: controller)
    }

    func updateUIViewController(_ stage: GuestStageController, context: Context) {}

    static func dismantleUIViewController(_ stage: GuestStageController, coordinator: ()) {
        stage.release()
    }
}
