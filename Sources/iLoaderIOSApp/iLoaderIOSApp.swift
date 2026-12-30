import SwiftUI
import UIKit
import iLoaderIOSCore

// Un icono de Inicio puede reanudar la misma escena del invitado. Ofrecer
// la salida en el menú del icono de AppLoader sin tapar controles del invitado.
final class AppLoaderSceneDelegate: NSObject, UIWindowSceneDelegate {
    static let showLibrary = Notification.Name("dev.isyco.apploader.library")
    /// Enlace con el que iOS arrancó AppLoader desde cero, conocido antes del primer cuadro.
    @MainActor static var launchURL: URL?

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        let recognized = shortcutItem.type == Self.showLibrary.rawValue
        if recognized { NotificationCenter.default.post(name: Self.showLibrary, object: nil) }
        completionHandler(recognized)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = AppLoaderSceneDelegate.self
        AppLoaderSceneDelegate.launchURL = options.urlContexts.first?.url
        return config
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        BackgroundRenewalManager.shared.registerHandlers()
        return true
    }
}

@main
struct iLoaderIOSApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var vm = AppViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .background { KeyboardDismissalHost() }
                .environmentObject(vm)
                .onOpenURL { vm.openGuestShortcut($0) }
                .onReceive(NotificationCenter.default.publisher(for: AppLoaderSceneDelegate.showLibrary)) { _ in
                    vm.activeGuestSession = nil
                }
                .onAppear {
                    BackgroundRenewalManager.shared.attach(viewModel: vm)
                }
                .onChange(of: scenePhase) { newPhase in
                    switch newPhase {
                    case .active:
                        vm.onAppBecameActive()
                    case .background:
                        vm.onAppMovedToBackground()
                    default:
                        break
                    }
                }
        }
    }
}

struct RootTabView: View {
    @EnvironmentObject private var vm: AppViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var musicLibrary = LibraryStore()
    @State private var selectedTab = 0
    /// Tapa la biblioteca mientras un icono de Inicio abre su app: al arrancar y en la foto que
    /// iOS guarda al salir. Solo para quien ya usa esos iconos.
    @State private var curtain = AppLoaderSceneDelegate.launchURL.flatMap(GuestShortcut.target) != nil

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                AppsTabView(switchToInstall: { selectedTab = 1 })
                    .tabItem {
                        Label("Apps", systemImage: "square.grid.2x2.fill")
                    }
                    .tag(0)

                InstallTabView()
                    .tabItem {
                        Label("Instalar", systemImage: "arrow.down.app.fill")
                    }
                    .badge(vm.catalogUpdateCount)
                    .tag(1)

                MusicTabView(library: musicLibrary)
                    .tabItem {
                        Label("Música", systemImage: "music.note")
                    }
                    .tag(2)

                SettingsTabView()
                    .keyboardDoneButton()
                    .tabItem {
                        Label("Ajustes", systemImage: "gearshape.fill")
                    }
                    .tag(3)
            }

            if vm.isBusy {
                VStack(spacing: ALSpacing.sm) {
                    ProgressView(value: Double(max(0.05, min(1.0, vm.progressValue))))
                        .progressViewStyle(.linear)
                    HStack {
                        if !reduceMotion {
                            ProgressView()
                                .scaleEffect(0.8)
                        }
                        Text(vm.progressStage.isEmpty ? "Trabajando…" : vm.progressStage)
                            .font(.footnote.weight(.medium))
                            .lineLimit(2)
                        Spacer()
                        Text("\(Int(vm.progressValue * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ALColor.textSecondary)
                        if let download = vm.downloadTask {
                            Button("Cancelar") { download.cancel() }
                                .font(.footnote.weight(.semibold))
                                .frame(minHeight: ALSpacing.touchMin)
                        }
                    }
                }
                .padding(ALSpacing.md)
                .background(.ultraThinMaterial, in: ALShape.card)
                .overlay(
                    ALShape.card
                        .strokeBorder(ALColor.separator, lineWidth: 1)
                )
                .padding(.horizontal, ALSpacing.lg)
                .padding(.bottom, ALSpacing.xl * 2 + ALSpacing.md)
                .accessibilityElement(children: .contain)
            }
        }
        .overlay {
            if curtain {
                let app = AppLoaderSceneDelegate.launchURL.flatMap(vm.guest(for:))
                GuestSplash(app: app, bundleURL: app.map(vm.containerBundleURL(for:)))
            }
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .background:
                AppLoaderSceneDelegate.launchURL = nil
                curtain = vm.usesHomeIcons
            case .active:
                Task {
                    // Un instante, por si detrás viene el enlace del icono.
                    if vm.leftHomeIconGuest || vm.activeGuestSession == nil {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                    }
                    vm.showLibraryAfterHomeIconGuest()
                    withAnimation(.easeOut(duration: 0.15)) { curtain = false }
                }
            default:
                break
            }
        }
        // Presentación única con `.id`: cambiar de invitado lo sustituye aquí mismo, sin pasar por la biblioteca.
        .fullScreenCover(isPresented: Binding(
            get: { vm.activeGuestSession != nil },
            set: { if !$0 { vm.activeGuestSession = nil } }
        )) {
            ZStack {
                Color.black.ignoresSafeArea()
                if let session = vm.activeGuestSession {
                    ContainerGuestRunnerView(
                        session: session,
                        controller: vm.guestHost.controller(for: session.guest),
                        pid: vm.guestProcesses[session.guest]?.pid,
                        bundleURL: vm.containerBundleURL(for: session.record),
                        others: vm.otherOpenGuests(than: session.guest),
                        onSwitch: { vm.launchContainerApp($0) },
                        onHide: { vm.activeGuestSession = nil },
                        onClose: { vm.closeGuest(session.record) }
                    )
                    .id(session.id)
                    if curtain && !session.showsHostMenu { GuestSplash(app: nil, bundleURL: nil) }
                }
            }
            .modifier(ErrorAlert(vm: vm, inGuest: true))
        }
        .sheet(item: $vm.twoFactorPrompt) { prompt in
            TwoFactorSheetView(prompt: prompt) {
                vm.twoFactorPrompt = nil
            }
            .interactiveDismissDisabled()
        }
        .alert(item: $vm.proposedUpdate) { update in
            Alert(title: Text("¿Actualizar AppLoader a \(update.version)?"),
                  message: Text("IPA diferente · SHA-256 \(update.archive.prefix(12))…\nInstala solo un archivo de confianza. iOS cerrará la app. Ábrela de nuevo para verificar."),
                  primaryButton: .default(Text("Instalar actualización")) { vm.installSelfUpdate(update) },
                  secondaryButton: .cancel(Text("Cancelar")))
        }
        .modifier(ErrorAlert(vm: vm, inGuest: false))
        .overlay(alignment: .top) {
            if let message = vm.statusMessage {
                ALToast(text: message)
                    .padding(.top, ALSpacing.sm)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .onTapGesture { vm.statusMessage = nil }
                    .id(message)
            }
        }
        .animation(ALMotion.easeOut(reduceMotion: reduceMotion), value: vm.statusMessage)
        .task(id: vm.statusMessage) {
            // Los avisos de éxito se van solos; los errores siguen en alerta.
            guard let shown = vm.statusMessage else { return }
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled, vm.statusMessage == shown {
                vm.statusMessage = nil
            }
        }
    }
}

/// El aviso sale sobre lo que esté al frente: lanzado desde la raíz, cerraba la app contenida abierta.
private struct ErrorAlert: ViewModifier {
    @ObservedObject var vm: AppViewModel
    let inGuest: Bool

    func body(content: Content) -> some View {
        content.alert(
            "No se pudo completar",
            isPresented: Binding(
                get: { vm.errorMessage != nil && (vm.activeGuestSession != nil) == inGuest },
                set: { if !$0 { vm.errorMessage = nil } }
            )
        ) {
            Button("Entendido", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }
}

struct TwoFactorSheetView: View {
    let prompt: PendingTwoFactorPrompt
    let dismissSheet: () -> Void

    @State private var code: String = ""
    @State private var validationError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Escribe el código de 6 dígitos que Apple mandó a tus dispositivos o por SMS.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Section {
                    TextField("123456", text: $code)
                        .keyboardType(.numberPad)
                        .font(.title2.monospacedDigit().weight(.semibold))
                        .multilineTextAlignment(.center)
                    if let err = validationError {
                        Text(err)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
            }
            .navigationTitle("Código de verificación")
            .keyboardDoneButton()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") {
                        prompt.resolve(nil)
                        dismissSheet()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enviar") {
                        do {
                            let clean = try Validators.sanitizeTwoFactorCode(code)
                            prompt.resolve(clean)
                            dismissSheet()
                        } catch {
                            validationError = error.localizedDescription
                        }
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
