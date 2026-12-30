import UIKit
import iLoaderIOSCore

/// Dueño de los controladores de los invitados vivos. Están fuera de SwiftUI a propósito: quitar la
/// vista de pantalla solo oculta la app; su proceso sigue hasta que alguien la cierra.
@MainActor
final class GuestHost {
    /// Más invitados a la vez agotan la memoria del iPhone; al abrir otro se cierra el menos usado.
    static let limit = 3

    private struct Live {
        let controller: UIViewController
        let handle: GuestSceneHandle
    }

    private var live: [UUID: Live] = [:]
    /// Procesos a los que ya se pidió salir. Hasta que terminen, sus datos no se tocan ni se reabren.
    private var closing: [UUID: Int] = [:]

    nonisolated static func isAlive(_ pid: Int) -> Bool { pid > 0 && getpgid(pid_t(pid)) > 0 }

    func controller(for guest: UUID) -> UIViewController? { live[guest]?.controller }

    func isClosing(_ guest: UUID) -> Bool { closing[guest].map(Self.isAlive) ?? false }

    func prepare(_ guest: UUID, folder: String, lcHomePath: String, bundlePath: String,
                 dataPath: String, lentBookmarks: [Data]? = nil, onEvent: @escaping (GuestSceneEvent) -> Void) {
        guard let created = ContainerHostBridge.createGuestSceneController(
            guestFolderName: folder,
            dataUUID: guest.uuidString,
            lcHomePath: lcHomePath,
            guestBundlePath: bundlePath,
            guestDataPath: dataPath,
            jitlessEnabled: true,
            lentBookmarks: lentBookmarks,
            onEvent: onEvent
        ) else { return }
        live[guest] = Live(controller: created.controller, handle: created.handle)
    }

    func close(_ guest: UUID, pid: Int?) {
        if let pid, Self.isAlive(pid) { closing[guest] = pid }
        live.removeValue(forKey: guest)?.handle.terminate()
    }

    /// El cierre forzado llega a los 2 s; el margen cubre lo que tarda iOS en retirar el proceso.
    func waitForExit(_ guest: UUID) async {
        for _ in 0..<40 where isClosing(guest) {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        closing[guest] = nil
    }
}

/// Coloca en pantalla el controlador de un invitado y, al retirarse, lo suelta sin terminarlo.
final class GuestStageController: UIViewController {
    private let guest: UIViewController

    init(guest: UIViewController) {
        self.guest = guest
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) no se usa") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        addChild(guest)
        guest.view.frame = view.bounds
        guest.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(guest.view)
        guest.didMove(toParent: self)
    }

    func release() {
        // Otra presentación pudo haberlo tomado ya.
        guard guest.parent === self else { return }
        guest.willMove(toParent: nil)
        guest.view.removeFromSuperview()
        guest.removeFromParent()
    }
}
