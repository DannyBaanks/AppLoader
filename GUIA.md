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

Mientras falte algo, la pestaña **Apps** muestra **Prepara AppLoader** con los tres pasos y su botón:

1. **Inicia sesión con tu Apple ID** (también en **Ajustes → Cuenta Apple**). El servidor Anisette v3 (`https://mac-ani.jkcoxson.com` por defecto) y guardar la contraseña en el **Keychain de iOS** están en **Opciones avanzadas**.
2. **Agrega el emparejamiento**: tu archivo `.mobiledevicepairing` (también en **Ajustes → Emparejamiento**).
3. **Conecta la VPN local**: activa **LocalDevVPN** (Wi-Fi encendido, Device IP `10.7.0.1`; también StosVPN/WireGuard loopback) y toca **Probar** (también en **Ajustes → VPN local**).

## 3. Importar aplicaciones (Nativa vs Contenedor)

En la pestaña **Instalar**:
1. Selecciona un archivo `.ipa` desde **Archivos**.
2. AppLoader inspecciona el paquete (Bundle ID, versión, iOS mínimo, extensiones, cifrado FairPlay) y evalúa la compatibilidad de cada modalidad.
3. Elige explícitamente una acción (AppLoader nunca cambia de modalidad por su cuenta):
   - **Instalar en este iPhone:** instalación nativa en SpringBoard.
   - **Abrir dentro de AppLoader:** extrae de forma atómica en `Documents/AppLoaderContainer`, parchea `MH_EXECUTE → MH_DYLIB` (sin tweaks) y firma con tu certificado activo en modo JIT-less.
   - **Más opciones → Solo firmar y exportar .ipa:** genera un `.ipa` firmado listo para compartir. Ahí mismo están **Más memoria para la app** y los **Detalles técnicos** (compatibilidad de cada modalidad).

## 4. Biblioteca unificada y gestión de Contenedores

En la pestaña **Apps**:
- Filtra con **Todas / En tu iPhone / En AppLoader**. Si algo vence pronto aparece un aviso con **Renovar**.
- **En tu iPhone (nativas):** cada fila muestra cuándo vence y el botón **Renovar** (Fast Refresh ~2s vía `misagent`). Toca la fila para la autorización individual de renovación automática (opt-in), el último intento y los detalles técnicos.
- **Deslizar a la izquierda:** en las nativas sale **Quitar** (solo la saca de la lista; no la desinstala del iPhone) y en las contenidas **Eliminar** (con opción de conservar sus datos). Siempre pide confirmar. AppLoader misma no se puede quitar.
- **Dentro de AppLoader (contenidas):** cada fila muestra si está lista y el botón **Abrir** (dentro de `LiveProcess`) o **Firmar** si hay que refirmarla. Toca la fila para **Volver a firmar**, **Actualizar con otro .ipa** (conserva datos), **Respaldar sus datos (.zip)** o **Eliminar** (con opción de conservar o borrar datos).
- **Varias abiertas a la vez:** en el botón flotante, **Volver a AppLoader** deja la app viva y su fila dice **Abierta**; al volver a abrirla, desde la lista o desde su icono de Inicio, aparece el mismo proceso sin pantalla de carga. **Cerrar** la termina. Quedan vivas hasta 3: al abrir otra se cierra la que llevas más tiempo sin usar. iOS también puede cerrar una oculta si le falta memoria.
- **Se cierran solas** antes de volver a firmarlas, actualizarlas, respaldarlas o eliminarlas, para no dañar sus datos.

## 5. Apps incluidas (p. ej. WebDriverAgent)

Algunas apps viajan **dentro del IPA de AppLoader** (`bundledapps/`, ver su `README.md`) y se gestionan solas desde el teléfono:

- **WebDriverAgent (WDA):** el servidor de control de UI que usa `iphone-control` (el daemon de la PC). Si el teléfono la pierde — la borraste, se venció, la reinstalaste desde la PC con otro certificado — AppLoader la reinstala **en segundos, sin PC**.
- **Restauración automática:** al abrir AppLoader, si WDA falta en la biblioteca (y hay emparejamiento con sesión Apple ID), se firma e instala on-device sola y queda con su renovación automática activa. Se intenta una vez por activación; puedes desactivarla en **Ajustes → Apps incluidas**.
- **Reinstalación manual:** en **Apps**, toca la fila de WDA y usa **Reinstalar** para forzarla a mano.
- **Identidad estable:** la firma on-device usa la MISMA convención que el daemon (`{bundle}.{team}`, p. ej. `…xctrunner.P6WK54T96J`), así que ambas vías reinstalan sobre la misma app, conservando datos; el daemon de la PC la encuentra igual.
- **Nota de confianza:** la primera firma con un certificado nuevo puede pedirte confiar de nuevo el perfil en **Ajustes → General → VPN y gestión de dispositivos**; también puede aparecer el prompt de **"Enable UI Automation"** (passcode del teléfono) — es normal una sola vez por certificado.
- **Renovación:** WDA queda en la cola de renovación automática como cualquier app nativa (Fast Refresh `misagent` ~2 s, perfil de 7 días). El daemon de la PC ya no necesita re-firmarla; si ambos firman, el último en firmar reemplaza al otro (mismo Apple ID, misma app, sin pérdida de datos).

## 6. Diagnósticos de verificación (LC-04 y LC-12)

En **Ajustes → Avanzado → Apps dentro de AppLoader (LiveContainer)**:
- **Probar modo JIT-less (LC-04):** firma `TestJITLess.dylib` con el motor Rust y valida que `dlopen` ejecuta su constructor sin JIT.
- **Auditar aislamiento de credenciales (LC-12):** lanza `LiveProcess.appex` en modo sonda para comprobar empíricamente en tu iPhone que el proceso invitado tiene otro PID y queda bloqueado al intentar leer `Documents/iLoaderIOS` y el Keychain de Apple ID.

## 7. Limitaciones conocidas

- Las apps contenidas comparten separación lógica de datos (`Data/Application/<UUID>` + slot Keychain), no son máquinas virtuales ni sandboxes independientes entre sí.
- No soportan notificaciones push remotas, widgets de SpringBoard ni binarios cifrados con FairPlay DRM.
- Renovar el perfil de AppLoader no refirma automáticamente los invitados si revocaste/cambiaste el certificado; en ese caso AppLoader marcará cuáles contenedores necesitan **Refirmar**.
- `BGTaskScheduler` es oportunista bajo control de iOS y no garantiza ejecución periódica fija.
