import SwiftUI
import UIKit
import iLoaderIOSCore

final class AppDelegate: NSObject, UIApplicationDelegate {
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
                .environmentObject(vm)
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
    @StateObject private var musicLibrary: LibraryStore
    @StateObject private var musicAudio: AudioEngine
    @State private var selectedTab = 0
    @State private var showNowPlaying = false

    init() {
        let store = LibraryStore()
        _musicLibrary = StateObject(wrappedValue: store)
        _musicAudio = StateObject(wrappedValue: AudioEngine(library: store))
    }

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

                MusicTabView(library: musicLibrary, audio: musicAudio)
                    .tabItem {
                        Label("Música", systemImage: "music.note")
                    }
                    .tag(2)

                AccountTabView()
                    .tabItem {
                        Label("Cuenta", systemImage: "person.crop.circle.fill")
                    }
                    .tag(3)

                SettingsTabView()
                    .tabItem {
                        Label("Ajustes", systemImage: "gearshape.fill")
                    }
                    .tag(4)
            }

            if !vm.isBusy, musicAudio.currentTrack != nil {
                MiniPlayerBar(library: musicLibrary, audio: musicAudio) {
                    showNowPlaying = true
                }
                .padding(.bottom, 52)
            }

            if vm.isBusy {
                VStack(spacing: 8) {
                    ProgressView(value: Double(max(0.05, min(1.0, vm.progressValue))))
                        .progressViewStyle(.linear)
                    HStack {
                        ProgressView()
                            .scaleEffect(0.8)
                        Text(vm.progressStage.isEmpty ? "Procesando…" : vm.progressStage)
                            .font(.footnote.weight(.medium))
                            .lineLimit(2)
                        Spacer()
                        Text("\(Int(vm.progressValue * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                }
                .padding(14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 60)
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            }
        }
        .fullScreenCover(item: $vm.activeGuestSession) { session in
            ContainerGuestRunnerView(
                session: session,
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
        .sheet(isPresented: $showNowPlaying) {
            NowPlayingView(library: musicLibrary, audio: musicAudio)
        }
        .sheet(item: $vm.twoFactorPrompt) { prompt in
            TwoFactorSheetView(prompt: prompt) {
                vm.twoFactorPrompt = nil
            }
            .interactiveDismissDisabled()
        }
        .alert(
            "Error",
            isPresented: Binding(
                get: { vm.errorMessage != nil },
                set: { if !$0 { vm.errorMessage = nil } }
            )
        ) {
            Button("Aceptar", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
        .alert(
            "Listo",
            isPresented: Binding(
                get: { vm.statusMessage != nil },
                set: { if !$0 { vm.statusMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { vm.statusMessage = nil }
        } message: {
            Text(vm.statusMessage ?? "")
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
                    Text("Apple requiere el código de verificación de 6 dígitos enviado a tus dispositivos de confianza o por SMS.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Section("Código de verificación") {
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
            .navigationTitle("Verificación 2FA")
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
