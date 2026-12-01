# AppLoader (`iLoaderIOS`)

Plataforma unificada nativa para iOS que combina **instalación/firma/renovación nativa (Rust + SwiftUI)** y **ejecución contenida (LiveContainer JIT-less vía `LiveProcess.appex`)** en una sola aplicación compilable 100% desde Linux.

## Modalidades

- **Nativa (`isideload` + `idevice`):** firma Mach-O local, transferencia AFC en chunks de 64 KB con `HeartbeatClient`, `installation_proxy`, Fast Refresh estilo SideStore vía `com.apple.misagent` (app principal + extensiones `.appex`), renovación automática opt-in (`BGTaskScheduler` + Keychain + `OperationSerializer` + verificación post-relanzamiento).
- **Contenedor (`LiveContainer` commit `f7965ef8`, AGPL-3.0):** extracción atómica validada contra ZIP traversal y FairPlay, parcheo `MH_EXECUTE → MH_DYLIB` sin inyección de tweaks por defecto, firma JIT-less con el mismo motor Rust y autoridad de certificados, y ejecución aislada en `PlugIns/LiveProcess.appex` con Security-Scoped Bookmarks estrictamente limitados al bundle y datos del invitado (sin acceso a `Documents/iLoaderIOS` ni al Keychain de Apple ID).

## Arquitectura del repositorio

- `rust-core/` (`libiloader_ios_core.a`): motor Rust `aarch64-apple-ios` (ABI C en `rust-core/include/iloader_ios.h`).
- `Sources/ContainerHost/` + `Sources/CContainerHost/`: adaptador Objective-C/C sobre `LiveContainerShared.framework` y `PlugIns/LiveProcess.appex` (incluye sondas LC-04 y LC-12).
- `Sources/iLoaderIOSCore/`: modelos puros, `RenewalPlanner`, `ContainerModels`, `IpaCompatibilityReport`, `AppLibraryStore` y `ProvisioningParser` (testeable en Linux con `swift test`).
- `Sources/iLoaderIOSApp/`: interfaz unificada SwiftUI (**Apps**, **Importar IPA**, **Cuenta**, **Ajustes**) con soporte condicional `APPLOADER_LIVECONTAINER`.
- `samples/GuestProbe/`: app SwiftUI propia sin DRM con contador persistente para validación física (LC-05, LC-08, LC-09).
- `docs/APPLOADER_GATES.md`: matriz de aceptación LC-01..LC-14 y evidencia verificada.
- `THIRD_PARTY_NOTICES.md`: auditoría de licencias (incluyendo obligaciones AGPL-3.0 de LiveContainer).

## Compilación y pruebas en Linux

```bash
# 1. Tests unitarios en Linux (Rust + Swift)
cargo test --manifest-path rust-core/Cargo.toml
HOME=/home/danny env -u XDG_CONFIG_HOME swift test

# 2. Descargar LiveContainer en el commit fijado (f7965ef8)
./scripts/fetch-livecontainer-upstream.sh

# 3. Compilar variante unificada (Native + LiveContainer) -> xtool/AppLoader.ipa
./scripts/build-ipa.sh

# 4. Compilar variante nativa pura sin LiveContainer (rollback) -> xtool/AppLoader-NativeOnly.ipa
APPLOADER_ENABLE_CONTAINER=0 ./scripts/build-ipa.sh
```

## Guía de uso y licencias

- Uso paso a paso en iPhone: [GUIA.md](GUIA.md)
- Matriz de gates y rollback: [docs/APPLOADER_GATES.md](docs/APPLOADER_GATES.md)
- Licencias y atribución (AGPL-3.0): [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
