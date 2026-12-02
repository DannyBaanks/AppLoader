# Third-Party Notices & License Compliance — AppLoader

Este documento registra los componentes de terceros integrados en **AppLoader** (`iLoaderIOS`), sus commits o versiones fijadas y las obligaciones reales de licencia al compilar y distribuir cada variante.

## 1. LiveContainer Runtime (variante unificada `APPLOADER_ENABLE_CONTAINER=1`)

- **Proyecto:** LiveContainer (`https://github.com/LiveContainer/LiveContainer`)
- **Commit fijado:** `f7965ef83fe281f008de180c2ac4a90f093451f9`
- **Licencia:** GNU Affero General Public License v3.0 (**AGPL-3.0**)
- **Componentes incorporados en `AppLoader.ipa`:**
  - `Frameworks/LiveContainerShared.framework` (compilado desde `LiveContainer/` + `litehook/`).
  - `Frameworks/TestJITLess.dylib` (compilado desde `TestJITLess/TestJITLess.m`).
  - `PlugIns/LiveProcess.appex` (extensión de proceso aislado basada en `LiveProcess/main.m` y `LiveProcess/LivePlugIn.m`, adaptada en `Sources/ContainerHost/AppLoaderLiveProcessMain.m`).
  - Adaptador host `Sources/ContainerHost/AppLoaderContainerHost.m` + `LiveContainerSwiftUI/MultitaskSupport/UIKitHooks.m`.
- **Parches no destructivos aplicados en compilación:**
  - `NSUserDefaults.m`: inicialización perezosa de `appleIdentifierPrefixes` para compatibilidad con Clang 21 (`scripts/build-livecontainer-runtime.sh`).
  - `AppLoaderLiveProcessMain.m`: eliminación de paso de secretos/contraseñas de certificado (usa marcador no secreto `APPLOADER_JITLESS_MANAGED`) y sonda de auditoría `auditProbe` (LC-12).
- **Obligaciones de redistribución (AGPL-3.0):**
  - Cualquier distribución de la variante unificada (`AppLoader.ipa`) constituye una obra combinada bajo **AGPL-3.0**.
  - Debe acompañar copia íntegra de la licencia AGPL-3.0 (`third_party/LiveContainer/LICENSE`), mantener avisos de copyright y poner a disposición el código fuente correspondiente completo (incluidos los scripts de compilación reproducibles `scripts/fetch-livecontainer-upstream.sh`, `scripts/build-livecontainer-runtime.sh`, `scripts/build-ipa.sh`).
  - **Variante nativa pura (`APPLOADER_ENABLE_CONTAINER=0` → `AppLoader-NativeOnly.ipa`):** no compila, no enlaza ni empaqueta ningún código ni binario de LiveContainer.

## 2. Motor de firma y comunicación iOS (`rust-core/`)

- **`isideload` (0.5.x):** autenticación Apple ID / GSA, Anisette v3, certificados, perfiles `.mobileprovision` y firmado Mach-O (`apple-codesign-quick`). Ver `rust-core/Cargo.toml` y `rust-core/Cargo.lock` para versiones exactas.
- **`apple-codesign-quick` (0.1.0, parche local en `rust-core/vendor/apple-codesign-quick`, licencia LGPL-2.1-or-later):** parcheado para omitir `CSSLOT_ENTITLEMENTS` (slot -5) y `CSSLOT_DER_ENTITLEMENTS` (slot -7) en binarios no ejecutables (`MH_DYLIB` / `MH_BUNDLE`), evitando el rechazo de AMFI/iOS `0xe8008029` (*"has entitlements but is not a main binary"*).
- **`idevice`:** protocolo local con iOS sobre TCP (`lockdownd`, `heartbeat`, `afc`, `installation_proxy`, `misagent`).
- **Ecosistema RustCrypto / Tokio / Zip / Plist:** licencias permisivas (MIT / Apache-2.0) registradas en `rust-core/Cargo.lock`.
- **iLoader Music (`rust-core/src/music/` + `Sources/iLoaderIOSApp/Music/`):** motor Rust de normalización, consenso multi-proveedor (iTunes, Deezer, MusicBrainz), etiquetado (`lofty` / `image`, licencias MIT/Apache-2.0) y túnel de descarga YouTube a `.m4a` con editor de metadatos para importar en ISyMusic PWA, portados desde `iloader-music` (`ff81b00`, licencia MIT).

## 3. Declaración de uso autorizado y DRM

- AppLoader no elude FairPlay DRM ni mecanismos de autenticación de aplicaciones de terceros.
- Los binarios cifrados (`LC_ENCRYPTION_INFO*` con `cryptid != 0`) se bloquean explícitamente en Rust (`is_macho_fairplay_encrypted`), Swift (`IpaCompatibilityReport`) y Objective-C (`LCIsMachOEncrypted`).
- La inyección de tweaks externos está desactivada por defecto (`dontInjectTweakLoader = true`, `dontLoadTweakLoader = true`, `inject_tweaks = false`).
