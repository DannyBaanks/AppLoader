# iLoaderIOS

Aplicación nativa de iOS estilo SideStore para firmar, instalar y refrescar archivos `.ipa` directamente desde el iPhone sin PC, compilada 100% en Linux con Rust (`aarch64-apple-ios`) + SwiftUI + `xtool`.

## Arquitectura

- **`rust-core/` (`libiloader_ios_core.a`)**: Motor nativo en Rust compilado a `aarch64-apple-ios` que integra `isideload` (autenticación Apple ID / GSA, Anisette v3 remoto, certificados, App IDs, firmado Mach-O / `apple-codesign-quick`) e `idevice` (lectura de `.mobiledevicepairing`, `lockdownd`, `afc` e `installation_proxy` sobre TCP hacia `10.7.0.1` vía StosVPN/WireGuard). Expone una ABI C en `rust-core/include/iloader_ios.h` con respuestas JSON UTF-8.
- **`Sources/iLoaderIOSCore/`**: Lógica pura en Swift (modelos Codable del contrato JSON, validadores de correo/IP/2FA/URL Anisette, seguimiento de expiración de 7 días y persistencia atómica `AppLibraryStore`). Testeable en Linux con `swift test`.
- **`Sources/CiLoaderCore/`**: Module map de Clang para enlazar `iloader_ios.h` desde Swift.
- **`Sources/iLoaderIOSApp/`**: Interfaz nativa SwiftUI (iOS 16+) con 4 pestañas:
  - **Apps**: Lista de apps firmadas con contador de 7 días y botón de refresco en 1 toque.
  - **Instalar**: Selector de `.ipa`, inspección real de `Info.plist`, opción `increased-memory-limit`, instalación directa en el iPhone o firmado + exportación (`ShareLink`).
  - **Cuenta**: Inicio de sesión Apple ID + modal 2FA nativo, presets de servidores Anisette v3, gestión de certificados (listar/revocar) y App IDs (cupo semanal/eliminar).
  - **Ajustes**: Importación de `.mobiledevicepairing`, configuración de IP local (`10.7.0.1`) y prueba real de conexión `lockdownd`.

## Requisitos de compilación en Linux

- Rust + `rustup target add aarch64-apple-ios`
- `clang` y `llvm-ar` (incluidos en `swiftly`)
- Swift 6+ y `xtool` con el SDK `darwin.artifactbundle` (`iPhoneOS.sdk`)

## Compilación y pruebas

```bash
# 1. Tests del motor Rust (host Linux)
cd rust-core && cargo test

# 2. Tests de lógica pura Swift (host Linux)
swift test

# 3. Cross-compilar Rust a aarch64-apple-ios y generar el .ipa con xtool
./scripts/build-ipa.sh
```

El `.ipa` generado queda en `xtool/iLoaderIOS.ipa`.

## Guía de uso humano

Consulta [GUIA.md](GUIA.md) para el paso a paso completo en el iPhone (emparejamiento inicial, StosVPN/WireGuard, Apple ID y renovación cada 7 días).
