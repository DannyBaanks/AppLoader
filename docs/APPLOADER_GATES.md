# AppLoader — Matriz de Gates y Evidencia (LC-01 .. LC-14)

- **Repositorio:** `AppLoader` (`iLoaderIOS`)
- **Rama activa:** `main`
- **Punto de rollback nativo (Fase A):** tag `baseline-native-v0` (commit `45f6370`)
- **Commit AppLoader integrado:** ver `git rev-parse HEAD`
- **Commit upstream LiveContainer fijado:** `f7965ef83fe281f008de180c2ac4a90f093451f9` (AGPL-3.0)
- **Toolchain Linux:** Rust `aarch64-apple-ios` (release), Swift `6.4.2`, `xtool` + `darwin.artifactbundle` (`iPhoneOS` SDK), Clang + `ld64.lld`
- **Dispositivo físico de validación:** iPhone físico por USB (`<DEVICE_UDID>`)

## Artefactos y hashes verificados

| Artefacto | Variante | Tamaño | SHA-256 |
|---|---|---:|---|
| `xtool/AppLoader-NativeOnly.ipa` | Nativa pura (`APPLOADER_ENABLE_CONTAINER=0`) | 15 MB | `56fa11dae6828c89adbcddc8e3f4114310087315f814d225cd0de12090ffa206` |
| `xtool/AppLoader.ipa` | Unificada Native + LiveContainer (`APPLOADER_ENABLE_CONTAINER=1`) | 5.3 MB | `23ac082e9872b02f512247bba8c3c6a2889510569806ce481a73b4df54f85da0` |
| `samples/GuestProbe/xtool/GuestProbe.ipa` | App invitada propia de prueba (sin DRM, contador persistente) | 139 KB | `ae1871555a15516ee2dd031c9e2fc5688ef361ea01e4c0aa76b23abbc652a528` |

## Pruebas automatizadas en host Linux

- `cargo test --manifest-path rust-core/Cargo.toml`: **5/5 PASS** (incluye `zip_traversal_and_fairplay_detection_guards`, `extract_guest_ipa_safe`, `parse_mobileprovision_extracts_real_expiration`, `fast_refresh_selects_main_and_extension_app_ids`).
- `env -u XDG_CONFIG_HOME swift test`: **11/11 PASS** (incluye `testContainerCompatibilityReconciliationAndSlotAllocation` y `testContainerStorePersistenceAndJournalRoundTrip`).

## Estado estricto de los Gates

| Gate | Criterio | Estado | Evidencia / Próxima acción |
|---|---|---|---|
| **LC-01** | Baseline nativa preservada | **DEMONSTRATED** | Tag `baseline-native-v0` (`45f6370`) intacto; variante `APPLOADER_ENABLE_CONTAINER=0` compilada (`AppLoader-NativeOnly.ipa`); 5/5 Rust + 11/11 Swift tests PASS. |
| **LC-02** | Compilación reproducible del runtime integrado | **DEMONSTRATED** | `fetch-livecontainer-upstream.sh` (`f7965ef8`), `build-livecontainer-runtime.sh` y `build-ipa.sh` compilan desde Linux `LiveContainerShared.framework`, `TestJITLess.dylib`, `LiveProcess.appex` y `AppLoader.ipa`; `llvm-objdump` y `llvm-nm` confirman RPATH `@executable_path/Frameworks` y weak-link `_UIFluidSliderInteraction`. |
| **LC-03** | IPA integrada instalada en iPhone físico | **DEMONSTRATED** | `xtool install --usb xtool/AppLoader.ipa` finalizó `[Provisioning] 100%`, `[Signing] 100%`, `[Installing] 100%`, `[Verifying] 100% — Successfully installed!`. |
| **LC-04** | Diagnóstico JIT-less satisfactorio | **DEMONSTRATED** | Corrida física #3 (`95c40ba`, 2026-12-02 00:41): `dlopen(TestJITLess.dylib)` PASS en dispositivo (`LC_JITLESS_TEST_LOADED=1`), firmado por `rust-core` sin entitlements en dylib (`b54518f`, 4 blobs) y con `CodeDirectory.identifier = XTL-<TEAM_ID>.dev.isyco.iloaderios` (`95c40ba`); SHA-256 verificado por USB `1a5327cf0f388d79b9951e347d7399ddb589a47e81ea53fda1669cfde5a1fd3c`. |
| **LC-05** | Aplicación invitada ejecutada correctamente | **DEMONSTRATED** | Corrida física #3 (`95c40ba`, 2026-12-02 00:46): app invitada real (**ISyCode Móvil**) importada, firmada JIT-less por `rust-core` y ejecutada correctamente en modo Contenedor en dispositivo físico. |
| **LC-06** | Biblioteca unificada funcional | **INFERRED** | Implementada en `AppsTabView` con filtros (`Todas`, `Nativas`, `Contenedores`, `Renovar`, `Errores`) y separación explícita de estados; desplegada en dispositivo, pendiente verificación visual. |
| **LC-07** | Ambas modalidades disponibles desde una misma interfaz | **INFERRED** | Implementada en `InstallTabView` con evaluación `IpaCompatibilityReport` y 3 acciones explícitas sin cambio automático de modalidad; pendiente prueba interactiva en dispositivo. |
| **LC-08** | Datos invitados preservados tras reinicio | **DEMONSTRATED** | Corrida física #3 (`95c40ba`, 2026-12-02 00:47): datos de la app invitada (**ISyCode Móvil**) preservados tras cerrar y reabrir AppLoader en dispositivo físico. |
| **LC-09** | Datos invitados preservados tras actualizar AppLoader | **NOT_DEMONSTRATED** | Pendiente reinstalar `AppLoader.ipa` por encima y verificar que `GuestProbe` y sus datos sobreviven intactos junto con `Documents/iLoaderIOS`. |
| **LC-10** | Renovación del host verificada después del relanzamiento | **NOT_DEMONSTRATED** | Baseline Fast Refresh (`45f6370`) ya validado en dispositivo; pendiente re-validar Fast Refresh de AppLoader `v0.2.0` (incluyendo perfil de `LiveProcess.appex`) y verificar fecha real tras relanzamiento. |
| **LC-11** | Invitados funcionales tras renovación y reconciliación | **NOT_DEMONSTRATED** | Reconciliación por `certSerial` cubierta en tests unitarios (`RenewalPlanner.reconcileContainerSignatures`); pendiente prueba física tras renovación del host. |
| **LC-12** | Auditoría de exposición de credenciales | **DEMONSTRATED** | Corrida física #2 (`30fe2cf`, 2026-12-01 17:01): `sandboxBlocked: true` (`errno=1: Operation not permitted`) y `keychainBlocked: true` (`Keychain OSStatus=-25300; sealedFile=BLOCKED (errno=1: Operation not permitted)`) dentro de `LiveProcess.appex`. |
| **LC-13** | Instalación inicial documentada y operaciones posteriores sin computadora | **INFERRED** | Documentado en `GUIA.md`; operaciones sin PC demostradas en `baseline-native-v0`. Pendiente ciclo completo con modo Contenedor. |
| **LC-14** | IPA final y cumplimiento de licencias | **INFERRED** | `THIRD_PARTY_NOTICES.md` y auditoría AGPL-3.0 documentados; pendiente cerrar LC-04..LC-12 para emitir la IPA final verificada. |
| **LC-15** | App incluida (WDA) integrada en el IPA | **INFERRED** | `bundledapps/WDA-unsigned.ipa` (SHA-256 `cc6cebffd2e30579962ffde1294c724559f50ae15e8f1a9908ec1180ae952076`, procedencia iphone-control) inyectado al `.app` por `scripts/build-ipa.sh` en ambas variantes; `BundledAppCatalog` + restauración on-device implementados; **26/26 Swift + 56/1 Rust PASS en host**. Pendiente: verificación física del IPA en dispositivo. |
| **LC-16** | Restauración on-device de la incluida sin PC | **DEMONSTRATED** (2026-12-11) | Causa del bloqueo: isideload 0.5.2 `update_bundle_id` rechazaba `PlugIns/WebDriverAgentRunner.xctest` (ID `com.facebook.WebDriverAgentRunner` fuera del prefijo `.xctrunner`); arreglo `normalize_xctest_plugin_ids` (4fb8ea0, test con el IPA real). Corrida física: WDA borrada del iPhone13,2 (iOS 18.7.8) → AppLoader la firma e instala on-device («WebDriverAgentRunner-Runner incluida instalada con renovación automática activa», 21:08 local) → daemon iphone-control arrancado después la lanza sin re-firmar (log 03:10:02Z «已在后台启动 WDA», 03:10:04Z «就绪»). Prerrequisito observado: cupo de 2 certificados de la cuenta gratis; con iloader + daemon + AppLoader hubo que revocar a mano el del daemon. |

## Frontera de seguridad y limitaciones documentadas

1. **Aislamiento Host ↔ Invitado:**
   - Las aplicaciones contenidas se lanzan **exclusivamente** en el proceso separado `PlugIns/LiveProcess.appex`.
   - Los Security-Scoped Bookmarks se restringen únicamente a `AppLoaderContainer/Documents/Applications/<guest>.app` y `AppLoaderContainer/Documents/Data/Application/<UUID>`.
   - `Documents/iLoaderIOS` (pairing, rust-storage, llaves, estado) y el Keychain de Apple ID (`dev.isyco.iloaderios.appleid`) **nunca** se comparten ni pasan a `LiveProcess`.
2. **Limitaciones reales de aplicaciones contenidas (no presentar como VM ni sandbox independiente por app):**
   - Entre distintas aplicaciones invitadas existe **separación lógica** de carpetas (`Data/Application/<UUID>`) y slots de Keychain (`keychainGroupId`), no un sandbox de kernel distinto por cada invitado.
   - Sin notificaciones push remotas nativas (APNs) ni registro de widgets/extensiones del sistema en SpringBoard.
   - Sin soporte para apps cifradas con FairPlay DRM.
   - Sin inyección de tweaks externos por defecto (`dontInjectTweakLoader=true`, `dontLoadTweakLoader=true`).
   - Aplicaciones que exijan JIT (p. ej. emuladores 32-bit o motores con páginas RWX) no funcionarán en modo JIT-less sin depurador externo.

## Condiciones de rollback

Si cualquiera de las pruebas físicas (LC-04..LC-12) falla de forma bloqueante o compromete el modo nativo:

```bash
# Opción 1: Recompilar e instalar la variante nativa pura desde esta rama
APPLOADER_ENABLE_CONTAINER=0 ./scripts/build-ipa.sh
xtool install --usb xtool/AppLoader-NativeOnly.ipa

# Opción 2: Volver al baseline nativo etiquetado
git checkout baseline-native-v0
./scripts/build-ipa.sh
```

## Registro cronológico de pruebas físicas y hallazgos (append-only)

### Corrida física #1 — 2026-12-01 16:34 (commit `6ae2dc2`, iPhone físico USB)
- **Observado en dispositivo:**
  - `AppLoader.ipa` abrió correctamente; `LiveProcess.appex` detectada y ejecutada (`pid: 2793`).
  - **LC-12 (parcial / hallazgo de seguridad):** `sandboxBlocked: true` (`fsDetail: "BLOCKED (errno=1: Operation not permitted)"`), pero **`keychainBlocked: false`** (`kcDetail: "EXPOSED: SecItemCopyMatching returned credential data"`).
    - **Causa raíz verificada (`xtool ds profiles list`):** Apple asigna `"keychain-access-groups": ["<TEAM_ID>.*"]` (wildcard) tanto al perfil principal como al de `LiveProcess.appex`, permitiendo que la extensión lea items planos del Keychain compartido.
    - **Remediación aplicada:** `KeychainStore.swift` migrado a Split-Key Envelope Encryption (`CryptoKit` AES-256-GCM + HKDF-SHA256): la clave KEK reside en Keychain (`dev.isyco.iloaderios.appleid.kek`) y tanto la llave de sellado (`.admin_kc_seal.key`) como el blob cifrado (`.appleid.sealed`) residen únicamente en `Documents/iLoaderIOS/` (bloqueado por kernel con `EPERM` para `LiveProcess`), purgando automáticamente el item plano legado `dev.isyco.iloaderios.appleid`.
  - **LC-04 / LC-05 (fallo de firma JIT-less):** `dlopen(TestJITLess.dylib)` devolvió `code signature invalid (errno=1) sliceOffset=0x00000000, codeBlobOffset=0x0000C150, codeBlobSize=0x00009000`; app invitada importada correctamente pero no abrió en `LiveProcess`.
    - **Causa raíz verificada (`xtool ds certificates list` + `xtool ds profiles list`):** los perfiles `XTL` instalados por `xtool` incluían únicamente el certificado `Apple Development`, excluyendo el certificado `iOS Development` usado por `rust-core` (`iLoaderIOS`). Además `build_rust_cms_signer` repetía `signer_certificate` en `certificate_chain`.
    - **Remediación aplicada:** corregido `build_rust_cms_signer` (`vec![wwdr, root]`), añadido botón **Sincronizar perfil JIT-less (misagent)** + reintento automático en LC-04 descargando Team Provisioning Profiles (`AppLoader` + `LiveProcess.appex`) con todos los certificados activos vía `misagent`, y preservación de errores `requestCancellationBlock` en `AppLoaderContainerHost.m`.

### Corrida física #2 — 2026-12-01 17:01 (commit `30fe2cf`, iPhone físico USB)
- **Observado en dispositivo + auditoría USB (`misagent` + `house_arrest` + `installation_proxy`):**
  - **LC-12 = DEMONSTRATED:** `sandboxBlocked: true` (`errno=1: Operation not permitted`), `keychainBlocked: true` (`kcDetail: "BLOCKED (Keychain OSStatus=-25300; sealedFile=BLOCKED (errno=1: Operation not permitted))"`). Split-Key AES-GCM cerró completamente la exposición del Keychain compartido.
  - **Sincronizar perfil JIT-less (misagent):** PASS; `misagent.copy_all()` confirmó en el dispositivo los perfiles `iOS Team Provisioning Profile` para `XTL-<TEAM_ID>.dev.isyco.iloaderios` y `.LiveProcess` con los certificados activos del equipo y el UDID del iPhone.
  - **Auditoría criptográfica de `TestJITLess.dylib` extraído del iPhone (`86352 B`):** `0/13` mismatches en páginas SHA-1/SHA-256, special slots `-2`/`-5` íntegros, y `openssl cms -verify -binary -CAfile AppleRoot.pem -ignore_critical` devolvió `rc=0 (CMS Verification successful)`.
  - **LC-04 sigue FAIL (`code signature invalid`):** `installation_proxy` confirmó discrepancia de identidad entre `AppLoader.app` (firmado por `xtool` con `Apple Development`) y `TestJITLess.dylib` (firmado por `rust-core` con `iPhone Developer`). Siguiente paso: sonda `F_ADDFILESIGS_RETURN` + `F_CHECK_LV` + control A/B (`hostCtrl` firmado por `xtool` vs `rust-core`) en `AppLoaderContainerHost.m` para aislar la razón exacta del kernel/AMFI.

### Corrida física #3 — 2026-12-02 00:41 (commits `b54518f` + `95c40ba`, iPhone físico USB)
- **Dos causas raíz exactas capturadas en vivo desde `amfid` + `AppleMobileFileIntegrity.kext` (`os_trace_relay`):**
  1. **Rechazo #1 (`0xe8008029`):** `AMFI: constraint violation .../TestJITLess.dylib has entitlements but is not a main binary`. `apple-codesign-quick` incrustaba `CSSLOT_ENTITLEMENTS` vacío en `MH_DYLIB`. **Fix (`b54518f`):** parche vendored en `rust-core/vendor/apple-codesign-quick` (`macho.rs`, `signature.rs`) vía `[patch.crates-io]` para omitir slots de entitlements en binarios no ejecutables (`MH_DYLIB` / `MH_BUNDLE`); `19/19` tests PASS.
  2. **Rechazo #2 (`AppleMobileFileIntegrityError Code=-415`):** `"The best matching profile does not match the entitlements of this file"`. Tras eliminar los entitlements en dylib, `amfid` validó los 4 blobs y el CMS pero rechazó el `CodeDirectory.identifier` porque usaba sufijos inventados (`*.TestJITLess`, `*.guest.*`) que no coinciden con el `application-identifier` exacto de un perfil gratuito sin wildcard. **Fix (`95c40ba`):** firmar `TestJITLess.dylib` y todos los Mach-O invitados con el `bundleIdentifier` exacto del host (`XTL-<TEAM_ID>.dev.isyco.iloaderios`, igual que `LiveContainer`/`ZSigner`).
- **Resultado verificado en dispositivo:**
  - **LC-04 = DEMONSTRATED:** `Probar modo JIT-less (LC-04)` devolvió **PASS** en pantalla del iPhone. `TestJITLess.dylib` extraído por USB (`86352 B`, SHA-256 `1a5327cf0f388d79b9951e347d7399ddb589a47e81ea53fda1669cfde5a1fd3c`) confirma `SuperBlob` de 4 blobs (`len=5963`, sin entitlements) y `ident='XTL-<TEAM_ID>.dev.isyco.iloaderios'` en ambos `CodeDirectory` (SHA-1 y SHA-256).
  - **LC-05 = DEMONSTRATED:** App invitada real (**ISyCode Móvil**) instalada y ejecutada correctamente en modo Contenedor JIT-less dentro de `AppLoader` en dispositivo físico.
  - **Siguientes gates pendientes:** verificar persistencia tras reinicio (**LC-08**, ya demostrado), supervivencia tras actualización de `AppLoader.ipa` (**LC-09**), y renovación + reconciliación (**LC-10**, **LC-11**).

