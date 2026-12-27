import SwiftUI
import UIKit
import iLoaderIOSCore

// Un icono de Inicio puede reanudar la misma escena del invitado. Ofrecer
// la salida en el menú del icono de AppLoader sin tapar controles del invitado.
final class AppLoaderSceneDelegate: NSObject, UIWindowSceneDelegate {
    static let showLibrary = Notification.Name("dev.isyco.apploader.library")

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
    @StateObject private var musicLibrary = LibraryStore()
    @State private var selectedTab = 0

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

                ModulesTabView()
                    .tabItem {
                        Label("Modulos", systemImage: "square.stack.3d.up.fill")
                    }
                    .tag(4)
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
                .accessibilityElement(children: .combine)
            }
        }
        .fullScreenCover(item: $vm.activeGuestSession) { session in
            ContainerGuestRunnerView(
                session: vm.activeGuestSession ?? session,
                onClose: {
                    vm.activeGuestSession = nil
                },
                onErrorRecorded: { msg in
                    vm.recordContainerRuntimeError(
                        bundleFolderName: session.record.bundleFolderName,
                        message: msg
                    )
                }
            )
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
        .alert(
            "No se pudo completar",
            isPresented: Binding(
                get: { vm.errorMessage != nil },
                set: { if !$0 { vm.errorMessage = nil } }
            )
        ) {
            Button("Entendido", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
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
