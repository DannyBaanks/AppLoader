# Guía de uso — AppLoader (iLoaderIOS + LiveContainer)

Esta guía explica cómo instalar, operar y validar **AppLoader** en tu iPhone combinando:
- **Modo Nativo:** firma, instala y renueva apps directamente en iOS sin PC cada 7 días (con Fast Refresh vía `com.apple.misagent`).
- **Modo Contenedor (LiveContainer JIT-less):** importa y ejecuta apps compatibles dentro del proceso aislado `LiveProcess.appex` sin instalarlas en SpringBoard y sin consumir el límite de 3 apps activas de cuentas gratuitas.

## 1. Instalación inicial (una sola vez desde PC)

1. Compila en Linux:
   ```bash
   ./scripts/fetch-livecontainer-upstream.sh
   ./scripts/build-ipa.sh
   ```
   - Artefacto unificado: `xtool/AppLoader.ipa`
   - Variante nativa pura sin LiveContainer (rollback): `APPLOADER_ENABLE_CONTAINER=0 ./scripts/build-ipa.sh` → `xtool/AppLoader-NativeOnly.ipa`
2. Instala `xtool/AppLoader.ipa` por USB usando `xtool install --usb xtool/AppLoader.ipa` (conservando `PlugIns/LiveProcess.appex` y `Frameworks/`).
3. En el iPhone, confía en tu perfil de desarrollador en **Ajustes → General → VPN y gestión de dispositivos** y mantén activo el **Modo de desarrollador**.

## 2. Aprovisionamiento local sin PC (LocalDevVPN + Pairing)

1. Importa tu archivo `.mobiledevicepairing` en **Ajustes → Archivo de emparejamiento**.
2. Activa **LocalDevVPN** (con Wi-Fi encendido y Device IP `10.7.0.1`; también compatible con StosVPN/WireGuard loopback) y pulsa **Probar conexión con lockdownd**.
3. En **Cuenta**, inicia sesión con tu Apple ID (Anisette v3 `https://mac-ani.jkcoxson.com`). Opcionalmente guarda credenciales en el **Keychain de iOS** para renovaciones oportunistas.

## 3. Importar aplicaciones (Nativa vs Contenedor)

En la pestaña **Instalar**:
1. Selecciona un archivo `.ipa` desde **Archivos**.
2. AppLoader inspecciona el paquete (Bundle ID, versión, iOS mínimo, extensiones, cifrado FairPlay) y evalúa la compatibilidad de cada modalidad.
3. Elige explícitamente una acción (AppLoader nunca cambia de modalidad por su cuenta):
   - **Firmar e instalar en este iPhone:** instalación nativa en SpringBoard.
   - **Importar como aplicación contenida:** extrae de forma atómica en `Documents/AppLoaderContainer`, parchea `MH_EXECUTE → MH_DYLIB` (sin tweaks) y firma con tu certificado activo en modo JIT-less.
   - **Solo firmar y exportar .ipa:** genera un `.ipa` firmado listo para compartir.

## 4. Biblioteca unificada y gestión de Contenedores

En la pestaña **Apps**:
- Usa los filtros **Todas / Nativas / Contenedores / Renovar / Errores**.
- **Apps Nativas:** muestran vencimiento real del perfil, botón **Renovar** (Fast Refresh ~2s vía `misagent`) y autorización individual de renovación automática (opt-in).
- **Apps Contenidas:** muestran estado del runtime, firma JIT-less y tamaño. Pulsa **Abrir** para lanzarlas dentro de `LiveProcess`, o el menú `•••` para **Refirmar**, **Actualizar IPA conservando datos**, **Exportar respaldo de datos (.zip)** o **Eliminar** (con opción de conservar o borrar datos).

## 5. Apps incluidas (p. ej. WebDriverAgent)

Algunas apps viajan **dentro del IPA de AppLoader** (`bundledapps/`, ver su `README.md`) y se gestionan solas desde el teléfono:

- **WebDriverAgent (WDA):** el servidor de control de UI que usa `iphone-control` (el daemon de la PC). Si el teléfono la pierde — la borraste, se venció, la reinstalaste desde la PC con otro certificado — AppLoader la reinstala **en segundos, sin PC**.
- **Restauración automática:** al abrir AppLoader, si WDA falta en la biblioteca (y hay emparejamiento con sesión Apple ID), se firma e instala on-device sola y queda con su renovación automática activa. Se intenta una vez por activación; puedes desactivarla en **Ajustes → Apps incluidas en el IPA**.
- **Reinstalación manual:** en **Apps**, la card de WDA muestra el badge **Incluida** y el botón **Reinstalar incluida** para forzarla a mano.
- **Identidad estable:** la firma on-device usa la MISMA convención que el daemon (`{bundle}.{team}`, p. ej. `…xctrunner.P6WK54T96J`), así que ambas vías reinstalan sobre la misma app, conservando datos; el daemon de la PC la encuentra igual.
- **Nota de confianza:** la primera firma con un certificado nuevo puede pedirte confiar de nuevo el perfil en **Ajustes → General → VPN y gestión de dispositivos**; también puede aparecer el prompt de **"Enable UI Automation"** (passcode del teléfono) — es normal una sola vez por certificado.
- **Renovación:** WDA queda en la cola de renovación automática como cualquier app nativa (Fast Refresh `misagent` ~2 s, perfil de 7 días). El daemon de la PC ya no necesita re-firmarla; si ambos firman, el último en firmar reemplaza al otro (mismo Apple ID, misma app, sin pérdida de datos).

## 6. Diagnósticos de verificación (LC-04 y LC-12)

En **Ajustes → Runtime Contenedor (LiveContainer)**:
- **Probar modo JIT-less (LC-04):** firma `TestJITLess.dylib` con el motor Rust y valida que `dlopen` ejecuta su constructor sin JIT.
- **Auditar aislamiento de credenciales (LC-12):** lanza `LiveProcess.appex` en modo sonda para comprobar empíricamente en tu iPhone que el proceso invitado tiene otro PID y queda bloqueado al intentar leer `Documents/iLoaderIOS` y el Keychain de Apple ID.

## 7. Limitaciones conocidas

- Las apps contenidas comparten separación lógica de datos (`Data/Application/<UUID>` + slot Keychain), no son máquinas virtuales ni sandboxes independientes entre sí.
- No soportan notificaciones push remotas, widgets de SpringBoard ni binarios cifrados con FairPlay DRM.
- Renovar el perfil de AppLoader no refirma automáticamente los invitados si revocaste/cambiaste el certificado; en ese caso AppLoader marcará cuáles contenedores necesitan **Refirmar**.
- `BGTaskScheduler` es oportunista bajo control de iOS y no garantiza ejecución periódica fija.
