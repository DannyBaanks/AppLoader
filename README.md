<div align="center">

<a href="#capturas">
  <img src="docs/assets/hero.png" alt="AppLoader — Sideloading nativo, LiveContainer JIT-less y túnel YouTube a M4A para iPhone" width="100%" />
</a>

<br /><br />

<img src="docs/assets/icon.svg" alt="AppLoader — Logo oficial familia ISyCo" width="96" height="96" />

<h1>AppLoader</h1>

<p>
  <strong>Sideloading nativo con Fast Refresh, ejecución contenida LiveContainer JIT-less sin límite de 3 apps y túnel YouTube a M4A con editor de metadatos para iPhone.</strong>
  <br />
  <sub>Compilable 100% desde Linux sin Mac ni Xcode · Motor Rust (<code>aarch64-apple-ios</code>) + SwiftUI + <code>LiveProcess.appex</code></sub>
</p>

<p>
  <img src="https://img.shields.io/badge/iOS-16.0%2B-0A84FF?style=flat-square&logo=apple&logoColor=white" alt="iOS 16+" />
  <img src="https://img.shields.io/badge/Core-Rust%20%2B%20SwiftUI-15151E?style=flat-square&labelColor=09090E&color=39FF88" alt="Rust + SwiftUI" />
  <img src="https://img.shields.io/badge/Runtime-LiveContainer%20JIT--less-9B5CFF?style=flat-square&labelColor=09090E" alt="LiveContainer JIT-less" />
  <img src="https://img.shields.io/badge/Build-Linux%20%2B%20xtool-20202D?style=flat-square&labelColor=09090E" alt="Linux + xtool" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0-15151E?style=flat-square&labelColor=09090E" alt="AGPL-3.0" /></a>
</p>

<p>
  <a href="https://github.com/DannyBaanks/AppLoader/releases/download/v0.7.0/AppLoader.ipa"><strong>Descargar AppLoader 0.7.0 para iPhone</strong></a>
  &nbsp;·&nbsp; <a href="#apple-id">¿Error de Apple ID −20970 o −29004?</a>
  &nbsp;·&nbsp; <a href="#renovar">Renovar y actualizar</a>
</p>

<p>
  <a href="#novedades">Novedades</a> &nbsp;&middot;&nbsp;
  <a href="#que-incluye">Características</a> &nbsp;&middot;&nbsp;
  <a href="#capturas">Capturas</a> &nbsp;&middot;&nbsp;
  <a href="#instalacion-rapida">Instalación</a> &nbsp;&middot;&nbsp;
  <a href="#guias-desplegables">Guía paso a paso</a> &nbsp;&middot;&nbsp;
  <a href="#arquitectura">Arquitectura</a> &nbsp;&middot;&nbsp;
  <a href="#seguridad-y-licencia">Seguridad y licencia</a>
</p>

</div>

---

<a id="apple-id"></a>
## Error de Apple ID en AppLoader o iLoader al iniciar sesión (-20970 y -29004)

Si ves `GrandSlam error during initial login request`, Apple rechazó la solicitud inicial **antes de comprobar la contraseña**. Aunque el mensaje mencione los datos de la cuenta, en esa etapa el error por sí solo no indica que debas cambiar tu contraseña.

| Mensaje de Apple | Qué revisar |
| --- | --- |
| `Auth error -20970: Your account information was entered incorrectly.` | Confirma el correo de tu cuenta Apple y actualiza la app donde aparece el error. |
| `Auth error -29004: This action could not be completed due to possible environment mismatch.` | Revisa la versión de la app y el servidor Anisette que usa para iniciar sesión. |

**Si falla AppLoader en el iPhone**, instala [AppLoader 0.7.0](https://github.com/DannyBaanks/AppLoader/releases/tag/v0.7.0). Desde la 0.6.6, AppLoader usa `isideload 1.0.2` para el inicio de sesión y Anisette. También muestra la etapa y el código del error sin volcar el registro de la cuenta. En **Ajustes → Cuenta Apple → Opciones avanzadas**, revisa el servidor que ya tenías elegido. Si confías en el servidor de iLoader, puedes probar **iLoader (ani.iloader.app)**.

**Si falla iLoader en la computadora** antes de instalar la IPA, actualiza primero iLoader. [iLoader 2.4.8](https://github.com/nab138/iloader/releases/tag/v2.4.8) incluye la corrección de `-20970`. Después selecciona el iPhone y pulsa **Importar IPA** para firmar e instalar `AppLoader.ipa`.

Si aparece `HTTP 429`, espera antes de volver a intentarlo. Para [reportar un fallo](https://github.com/DannyBaanks/AppLoader/issues), incluye la app, su versión, la etapa y el código. Evita compartir registros completos, correos, contraseñas y códigos de verificación.

<a id="renovar"></a>
### ¿Renové y sigue apareciendo la versión anterior?

**Renovar** actualiza la vigencia del perfil de firma. Si tenías la 0.6.2, seguirás viendo 0.6.2 después de renovar. Para cambiar de versión, descarga la nueva IPA sin firmar y fírmala con la misma cuenta y el mismo equipo de desarrollo que usaste al instalarla.

Si la fecha de vencimiento sigue igual, activa el Wi-Fi y tu VPN local (LocalDevVPN o StosVPN). En AppLoader, abre **Ajustes → VPN local → Probar conexión**. Cuando se conecte, vuelve a **Apps → Renovar** y comprueba la fecha.

### Actualizar AppLoader desde una IPA con Linux y el iPhone

Si ya tienes AppLoader y funciona la firma en el iPhone, puedes actualizarlo desde la propia app. Probamos estos pasos al pasar de la compilación 9 a la 11 de la versión 0.6.6.

1. Descarga [AppLoader.ipa](https://github.com/DannyBaanks/AppLoader/releases/download/v0.7.0/AppLoader.ipa) y conecta el iPhone desbloqueado por USB.
2. En el gestor de archivos de Linux, abre el área de documentos del iPhone y copia la IPA a la carpeta **AppLoader**. Puedes nombrarla `AppLoader-0.7.0-12.ipa` para distinguirla de descargas anteriores.
3. Con la VPN local activa, abre **Apps** en AppLoader y toca la fila **AppLoader**. Pulsa **Actualizar AppLoader con un .ipa**.
4. En el selector de Archivos, abre **En mi iPhone → AppLoader** y elige la IPA. Para este release, comprueba que el aviso indique **0.7.0 (12)** y que el SHA-256 empiece por `950e85632fa6`.
5. Pulsa **Instalar actualización**. iOS cerrará la app. Vuelve a abrirla y busca **AppLoader 0.7.0 (12) actualizado y verificado**. AppLoader guarda la IPA verificada para futuras renovaciones.

Si tu versión todavía no ofrece esta opción o el inicio de sesión falla antes de firmar, usa **Importar IPA** en iLoader desde la computadora.

Desde la 0.7.0 también puedes buscar versiones nuevas en **Instalar → Nuestras apps**, sin pasar por la computadora.

**Teclado** · Toca fuera del campo o pulsa **Listo** para ocultarlo sin cambiar de pestaña. También puedes usar **Listo** en el teclado numérico del código de verificación.

---

<a id="novedades"></a>
<h2>Novedades de la 0.7.0</h2>

<div align="center">
  <img src="docs/assets/contained-apps.png" alt="ISyMusic e ISyCode Móvil abiertas a la vez dentro de AppLoader, sin instalarlas en iOS" width="620" />
  <br />
  <sub>Capturas directas de un iPhone 12 con iOS 18.7.8. Las dos apps estaban abiertas a la vez, cada una con su propio proceso, y ninguna estaba instalada en iOS.</sub>
</div>

<br />

- **Varias apps abiertas a la vez.** Hasta 3 apps contenidas siguen vivas al volver a AppLoader. Al reabrirlas aparecen donde las dejaste, sin pantalla de carga, y la música sigue sonando mientras usas otra.
- **Salto directo.** El botón flotante muestra **Ir a…** con las otras apps abiertas. Puedes arrastrarlo al borde que prefieras.
- **AppLoader 2.** Una segunda copia, creada y firmada en el propio iPhone, para las apps que abres con su icono de Inicio. Así tienen su tarjeta en el selector y AppLoader queda libre. [Cómo crearla](#apploader-2)
- **Nuestras apps.** ISyCode Móvil, ISyMusic, ISyWebKit y AppLoader se descargan desde GitHub Releases. Antes de firmar se comprueba su huella SHA-256.
- **Más bibliotecas.** Catálogos de otros autores en formato AltStore/SideStore, apagados hasta que tú los actives.
- **Iconos reales.** La biblioteca muestra el icono que trae cada <code>.ipa</code>.

---

<a id="que-incluye"></a>
<h2>Qué incluye AppLoader</h2>

<table>
  <tr>
    <td width="33.3%" valign="top">
      <h3>01 &middot; Modo Nativo (iOS)</h3>
      <p>Firma, instala y renueva archivos <code>.ipa</code> directamente desde tu iPhone sin PC usando tu cuenta Apple ID y túnel local.</p>
      <ul>
        <li>Firmado Mach-O local con <code>isideload</code> y transferencia AFC con <code>HeartbeatClient</code>.</li>
        <li><strong>Fast Refresh (~2 s)</strong> vía <code>com.apple.misagent</code> para la app principal y sus extensiones <code>.appex</code>.</li>
        <li>Renovación automática opt-in con <code>BGTaskScheduler</code> y cola serializada.</li>
      </ul>
    </td>
    <td width="33.3%" valign="top">
      <h3>02 &middot; Modo Contenedor (JIT-less)</h3>
      <p>Importa y ejecuta aplicaciones compatibles dentro de <code>LiveProcess.appex</code> sin instalarlas en SpringBoard ni consumir el límite de 3 apps activas.</p>
      <ul>
        <li>Parcheo <code>MH_EXECUTE &rarr; MH_DYLIB</code> sin inyección de tweaks externos por defecto.</li>
        <li>Firma JIT-less sin entitlements en dylib y con el Bundle ID exacto del host (evita rechazos AMFI <code>-415</code> / <code>0xe8008029</code>).</li>
        <li>Hasta 3 apps abiertas a la vez, cada una con su proceso, y salto directo entre ellas.</li>
        <li>Aislamiento verificado por kernel (LC-12) + respaldo <code>.zip</code> y actualización conservando datos.</li>
        <li>Icono propio en Inicio para cada app contenida (<em>detalles de la app &rarr; Agregar a Inicio</em>), con una guía deslizable paso a paso: usa el icono del <code>.ipa</code>, abre esa app directo y sin el botón flotante. El icono de AppLoader sigue abriendo la biblioteca; la app se queda abierta detrás. Con <a href="#apploader-2">AppLoader 2</a> tienen su propia ventana.</li>
      </ul>
    </td>
    <td width="33.3%" valign="top">
      <h3>03 &middot; Túnel YouTube &rarr; ISyMusic</h3>
      <p>Descarga audio desde YouTube directo a tu iPhone en formato <code>.m4a</code> estándar con etiquetas y portada, sin duplicar un reproductor.</p>
      <ul>
        <li>Búsqueda y enlaces públicos sin cuenta, más OAuth2 PKCE opcional para <em>Me gusta (LM)</em> y playlists privadas.</li>
        <li>Remux nativo con <code>AVAssetExportSession</code> (<code>ftypM4A</code>) y carpeta destino personalizable.</li>
        <li>Editor individual y por lote con <code>lofty</code> + iTunes / Deezer / MusicBrainz y manifiestos reversibles.</li>
      </ul>
    </td>
  </tr>
</table>

---

<a id="capturas"></a>
<h2>Capturas de la interfaz</h2>

<p><sub>Renders vectoriales fieles a las vistas SwiftUI reales de <code>Sources/iLoaderIOSApp/</code> (<code>AppsTabView</code>, <code>InstallTabView</code>, <code>MusicTabView</code> y <code>YouTubeDownloadView</code>).</sub></p>

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/screen-apps.png" alt="Pestaña Apps — Biblioteca unificada Nativas y Contenedores" width="290" />
      <br />
      <strong>Biblioteca unificada (Apps)</strong>
      <br />
      <sub>Filtros por modalidad, estado de Apple ID / Pairing / Contenedor, lanzamiento JIT-less y Fast Refresh.</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/screen-install.png" alt="Pestaña Instalar — Inspector IPA y compatibilidad" width="290" />
      <br />
      <strong>Inspector .ipa y elección explícita (Instalar)</strong>
      <br />
      <sub>Inspección de Bundle ID, extensiones y FairPlay DRM antes de elegir instalación nativa, contenida o exportación firmada.</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/screen-music-yt.png" alt="Pestaña Música — Túnel YouTube y barra para ISyMusic" width="290" />
      <br />
      <strong>Túnel YouTube a M4A (Música &rarr; YouTube)</strong>
      <br />
      <sub>Búsqueda directa, carpeta destino, OAuth opcional y barra inferior con acceso a Archivos y Compartir para ISyMusic PWA.</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/screen-music-metadata.png" alt="Pestaña Descargadas — Editor de metadatos y portadas HD" width="290" />
      <br />
      <strong>Descargadas y editor de metadatos (lofty)</strong>
      <br />
      <sub>Edición exacta de título, artista, álbum, año y pista, renombrado opcional y búsqueda de portada HD en iTunes / Deezer / MusicBrainz.</sub>
    </td>
  </tr>
</table>

---

<a id="instalacion-rapida"></a>
<h2>Instalación rápida desde Linux</h2>

<p>AppLoader se compila de punta a punta en <strong>Linux</strong> (sin macOS ni Xcode) mediante Rust <code>aarch64-apple-ios</code> y <code>xtool</code>, y se instala en el iPhone por USB una sola vez. Después de la configuración inicial, firmas, contenedores y renovaciones corren directo en el teléfono.</p>

```bash
# 1. Clonar el repositorio
git clone https://github.com/DannyBaanks/AppLoader.git
cd AppLoader

# 2. Descargar el runtime LiveContainer en el commit fijado (f7965ef8, AGPL-3.0)
./scripts/fetch-livecontainer-upstream.sh

# 3. Compilar el paquete unificado y regenerar el motor de inicio de sesión
REBUILD_RUST=1 ILOADER_YT_OAUTH_CREDENTIALS_FILE=/dev/null ./scripts/build-ipa.sh

# 4. Instalar en tu iPhone conectado por USB
xtool install --usb xtool/AppLoader.ipa
```

<table>
  <tr>
    <th align="left">Variante de compilación</th>
    <th align="left">Comando</th>
    <th align="left">Artefacto generado</th>
    <th align="left">Incluye LiveContainer</th>
  </tr>
  <tr>
    <td><strong>Unificada (por defecto)</strong></td>
    <td><code>./scripts/build-ipa.sh</code></td>
    <td><code>xtool/AppLoader.ipa</code></td>
    <td>Sí (<code>LiveProcess.appex</code> + frameworks)</td>
  </tr>
  <tr>
    <td><strong>Nativa pura (rollback)</strong></td>
    <td><code>APPLOADER_ENABLE_CONTAINER=0 ./scripts/build-ipa.sh</code></td>
    <td><code>xtool/AppLoader-NativeOnly.ipa</code></td>
    <td>No (0 código ni binarios de LiveContainer)</td>
  </tr>
</table>

---

<a id="guias-desplegables"></a>
<h2>Guía completa paso a paso</h2>

<p>Despliega únicamente la sección que necesites:</p>

<details open>
  <summary><strong>1. Requisitos de compilación en Linux y pruebas unitarias</strong></summary>
  <br />

  <h4>Dependencias del host</h4>
  <ul>
    <li><strong>Rust + target iOS:</strong> <code>rustup target add aarch64-apple-ios</code></li>
    <li><strong>Clang / LLVM:</strong> <code>clang</code>, <code>llvm-ar</code>, <code>zip</code>, <code>unzip</code>, <code>git</code></li>
    <li><strong>xtool + Darwin Swift SDK:</strong> instalado en <code>~/.swiftpm/swift-sdks/darwin.artifactbundle</code> (configurado con <code>xtool setup</code>). Si tu SDK está en otra ruta, exporta <code>XTOOL_SDK_BUNDLE</code> y <code>SDKROOT</code>.</li>
  </ul>

  <h4>Variables útiles de compilación</h4>
  <table>
    <tr>
      <th align="left">Variable</th>
      <th align="left">Valor por defecto</th>
      <th align="left">Efecto</th>
    </tr>
    <tr>
      <td><code>APPLOADER_ENABLE_CONTAINER</code></td>
      <td><code>1</code></td>
      <td><code>1</code> compila variante unificada con LiveContainer; <code>0</code> compila variante nativa pura.</td>
    </tr>
    <tr>
      <td><code>REBUILD_RUST</code></td>
      <td><code>0</code></td>
      <td><code>1</code> fuerza recompilar <code>libiloader_ios_core.a</code> incluso si ya existe.</td>
    </tr>
    <tr>
      <td><code>REBUILD_LC</code></td>
      <td><code>1</code></td>
      <td><code>0</code> reutiliza <code>build/livecontainer/</code> ya compilado para iteraciones rápidas en Swift (~20 s).</td>
    </tr>
    <tr>
      <td><code>ILOADER_YT_OAUTH_CREDENTIALS_FILE</code></td>
      <td><em>ninguno</em></td>
      <td>Ruta local opcional a un <code>credentials.json</code> de Google OAuth para inyectarlo solo en tu build personal sin guardar secretos en git.</td>
    </tr>
  </table>

  <h4>Ejecutar pruebas automatizadas en Linux</h4>

```bash
cargo test --manifest-path rust-core/Cargo.toml
env -u XDG_CONFIG_HOME swift test
```

</details>

<details>
  <summary><strong>2. Configuración inicial en el iPhone (operación sin PC)</strong></summary>
  <br />

  <ol>
    <li><strong>Confiar en tu perfil y habilitar Modo de desarrollador:</strong>
      en tu iPhone ve a <kbd>Ajustes</kbd> &rarr; <kbd>General</kbd> &rarr; <kbd>VPN y gestión de dispositivos</kbd> y confía en tu certificado. Asegúrate de mantener activo <kbd>Privacidad y seguridad</kbd> &rarr; <kbd>Modo de desarrollador</kbd>.</li>
    <li><strong>Importar archivo de emparejamiento (<code>.mobiledevicepairing</code>):</strong>
      abre AppLoader &rarr; pestaña <kbd>Ajustes</kbd> &rarr; <strong>Archivo de emparejamiento</strong> y selecciona tu <code>.mobiledevicepairing</code> desde Archivos (puedes generarlo con <em>JITTERBUGPAIR</em> / <em>SideStore Pairing</em> o <code>idevicepair</code>).</li>
    <li><strong>Activar túnel loopback local:</strong>
      enciende <strong>LocalDevVPN</strong> (o <em>StosVPN</em> / WireGuard loopback) con Wi-Fi activo y dirección de dispositivo <code>10.7.0.1</code>. En AppLoader pulsa <strong>Ajustes → VPN local → Probar conexión</strong> para confirmar comunicación.</li>
    <li><strong>Iniciar sesión con Apple ID:</strong>
      ve a <kbd>Ajustes</kbd> → <kbd>Cuenta Apple</kbd> e inicia sesión (Anisette v3 por defecto: <code>https://mac-ani.jkcoxson.com</code>). Opcionalmente guarda tus credenciales en el almacén sellado (<strong>Split-Key AES-256-GCM</strong>) si deseas activar renovaciones automáticas opt-in.</li>
    <li><strong>Fast Refresh (~2 s):</strong>
      en la pestaña <kbd>Apps</kbd>, pulsa <strong>Renovar</strong> en cualquier app nativa para refrescar su <code>.mobileprovision</code> vía <code>com.apple.misagent</code> sin recompilar ni volver a transferir el <code>.ipa</code>.</li>
  </ol>

</details>

<details>
  <summary><strong>3. Usar el Modo Contenedor (LiveContainer JIT-less)</strong></summary>
  <br />

  <p>El modo Contenedor ejecuta aplicaciones compatibles dentro de <code>PlugIns/LiveProcess.appex</code> sin instalarlas en SpringBoard y sin consumir el límite de 3 aplicaciones activas de las cuentas gratuitas de Apple.</p>

  <ol>
    <li>Ve a <kbd>Ajustes</kbd> &rarr; <strong>Runtime Contenedor (LiveContainer)</strong> y pulsa <strong>Sincronizar perfil JIT-less (misagent)</strong> con LocalDevVPN activo.</li>
    <li>Ejecuta los dos autodiagnósticos integrados para verificar tu entorno:
      <ul>
        <li><strong>Probar modo JIT-less (LC-04):</strong> firma <code>TestJITLess.dylib</code> con el motor Rust y valida que <code>dlopen</code> ejecuta su constructor sin JIT.</li>
        <li><strong>Auditar aislamiento de credenciales (LC-12):</strong> lanza <code>LiveProcess.appex</code> en modo sonda y comprueba que el proceso invitado recibe <code>EPERM</code> al intentar leer <code>Documents/iLoaderIOS</code> y el Keychain de Apple ID.</li>
      </ul>
    </li>
    <li>En la pestaña <kbd>Instalar</kbd>, selecciona un archivo <code>.ipa</code> sin FairPlay DRM, revisa el panel de compatibilidad y elige <strong>Importar como aplicación contenida</strong>.</li>
    <li>Desde la pestaña <kbd>Apps</kbd>, pulsa <strong>Abrir</strong> para lanzarla, o usa el detalle de la app para <strong>Refirmar</strong>, <strong>Actualizar IPA conservando datos</strong>, <strong>Exportar respaldo (.zip)</strong> o <strong>Eliminar</strong>.</li>
    <li>Con una app abierta, toca el botón flotante: <strong>Volver a AppLoader</strong> la deja viva, <strong>Ir a…</strong> salta a otra abierta y <strong>Cerrar</strong> la termina. Al abrir una cuarta se cierra la que llevas más tiempo sin usar. iOS también puede cerrar una oculta si le falta memoria.</li>
  </ol>

  <a id="apploader-2"></a>
  <h4>AppLoader 2: una ventana aparte para tus apps con icono</h4>
  <ol>
    <li>Con la VPN local activa, abre <kbd>Ajustes</kbd> &rarr; <strong>AppLoader 2</strong> &rarr; <strong>Crear</strong>. AppLoader hace y firma una copia de sí misma, sin descargar nada.</li>
    <li>En los detalles de cada app, usa <strong>Agregar a Inicio</strong>. Los iconos que ya tenías funcionan, pero pasan un momento por AppLoader hasta que los agregues otra vez.</li>
    <li>Cuando actualices AppLoader, vuelve ahí y toca <strong>Actualizar AppLoader 2</strong>.</li>
  </ol>
  <p>Ocupa uno de los 3 lugares de una cuenta gratuita y se renueva como las demás. Los datos no se mueven: AppLoader le presta el permiso de cada carpeta. Una app nunca queda abierta en las dos a la vez.</p>

  <blockquote>
    <strong>Nota sobre límites del contenedor:</strong> entre distintas apps invitadas existe separación lógica de carpetas (<code>Data/Application/&lt;UUID&gt;</code>) y slots de Keychain, no un sandbox de sistema distinto por cada invitado. No soporta FairPlay DRM, notificaciones push remotas (APNs), widgets de SpringBoard ni motores que requieran JIT estricto.
  </blockquote>

</details>

<details>
  <summary><strong>4. Nuestras apps y bibliotecas de otros autores</strong></summary>
  <br />

  <ul>
    <li><strong>Nuestras apps</strong> (pestaña <kbd>Instalar</kbd>): <strong>Obtener</strong> te deja elegir entre abrir la app dentro de AppLoader o instalarla en el iPhone. Ninguna se instala sola. <strong>Actualizar</strong> aparece cuando hay una versión nueva y conserva los datos.</li>
    <li><strong>Más bibliotecas:</strong> PokeMMO, UTM, DolphiniOS, Provenance, AltStore, la comunidad de SideStore o la que agregues por enlace <code>https</code>. ISyCo no hace ni revisa esas apps.</li>
    <li><strong>Comprobación:</strong> nuestras apps se comparan con la huella SHA-256 que declara GitHub. Muchas bibliotecas de otros autores no publican huella; en ese caso solo se comprueba el Bundle ID y la fila lo indica.</li>
    <li><strong>Privacidad:</strong> AppLoader consulta la API pública de GitHub al abrirse, como mucho cada 6 horas, sin enviar tu cuenta. Las otras bibliotecas no se consultan hasta que las activas.</li>
  </ul>

</details>

<details>
  <summary><strong>5. Túnel YouTube a iPhone, metadatos HD y flujo hacia ISyMusic PWA</strong></summary>
  <br />

  <p>La pestaña <kbd>Música</kbd> está enfocada exclusivamente en <strong>descargar</strong> y <strong>etiquetar</strong> audio para tu reproductor externo (por ejemplo, <a href="https://github.com/DannyBaanks/ISyMusic">ISyMusic</a>), sin duplicar controles de reproducción.</p>

  <h4>A. Descarga directa sin cuenta</h4>
  <ol>
    <li>En <kbd>Música</kbd> &rarr; <kbd>YouTube</kbd>, escribe una búsqueda o pega cualquier enlace de YouTube, YouTube Music o playlist pública.</li>
    <li>Opcionalmente elige tu <strong>Carpeta de descarga</strong> (por defecto <code>Archivos &rarr; En mi iPhone &rarr; AppLoader &rarr; Music</code>).</li>
    <li>Activa o desactiva <strong>Tags HD</strong> y pulsa <strong>Descargar</strong>. Cada pista se descarga vía InnerTube en Rust, se reempaqueta de <code>ftypdash</code> a <code>ftypM4A</code> estándar con <code>AVAssetExportSession</code> y recibe portada + etiquetas con <code>lofty</code>.</li>
  </ol>

  <h4>B. Conectar cuenta Google (OAuth2 PKCE) para "Me gusta" (LM) y playlists privadas</h4>
  <ul>
    <li>Crea un cliente OAuth de tipo <em>Desktop App</em> en Google Cloud Console con <strong>YouTube Data API v3</strong> habilitada (scope <code>youtube.readonly</code>) y añade <code>http://127.0.0.1:42813</code> a los URIs de redireccionamiento autorizados.</li>
    <li>En la tarjeta <strong>Cuenta YouTube (OAuth)</strong>, importa tu archivo <code>client_secret.json</code> (o ingresa Client ID / Secret manualmente) y pulsa <strong>Conectar</strong>.</li>
    <li>Para builds personales sin reimportar credenciales en cada reinstalación, puedes compilar localmente definiendo <code>ILOADER_YT_OAUTH_CREDENTIALS_FILE=/ruta/a/credentials.json</code>; el repositorio nunca almacena secretos.</li>
  </ul>

  <h4>C. Editar metadatos e importar a tu PWA de ISyMusic</h4>
  <ol>
    <li>Cambia a la pestaña <kbd>Descargadas</kbd> para ver tus <code>.m4a</code> (incluyendo los guardados en tu carpeta personalizada).</li>
    <li>Toca cualquier pista para abrir <strong>Editar metadatos</strong>: corrige Título, Artista, Álbum, Año o Nº de pista, activa opcionalmente <strong>Renombrar a Artista - Título</strong>, o pulsa <strong>Buscar metadatos y portada HD</strong> (iTunes / Deezer / MusicBrainz) y elige portada. También puedes procesar toda la biblioteca en lote con <strong>Auto-etiquetar (HD)</strong> y revertir cambios desde el manifiesto.</li>
    <li>Usa la barra inferior <strong>Listo para tu PWA de ISyMusic</strong>: pulsa <strong>Archivos</strong> para abrir la carpeta exacta o <strong>Compartir</strong> para exportar los <code>.m4a</code>. Luego abre tu ícono de <strong>ISyMusic en Inicio</strong> &rarr; <strong>Importar</strong> &rarr; selecciona esa carpeta.
      <br /><sub><em>Por diseño de iOS, los WebClips (PWAs añadidos a la pantalla de inicio) no tienen URL scheme ni Universal Link, por lo que una app nativa no puede invocarlos directamente sin abrir Safari.</em></sub>
    </li>
  </ol>

</details>

<details>
  <summary><strong>6. Arquitectura técnica y estructura del repositorio</strong></summary>
  <br />

  <div align="center">
    <img src="docs/assets/architecture.png" alt="Arquitectura de AppLoader en 4 capas" width="100%" />
  </div>

  <br />

  <table>
    <tr>
      <th align="left">Ruta</th>
      <th align="left">Responsabilidad</th>
    </tr>
    <tr>
      <td><code>rust-core/</code></td>
      <td>Biblioteca estática Rust <code>libiloader_ios_core.a</code> (<code>aarch64-apple-ios</code>), ABI C en <code>rust-core/include/iloader_ios.h</code>, cliente <code>isideload</code>/<code>idevice</code>, parche vendored <code>apple-codesign-quick</code> y motor de música InnerTube + <code>lofty</code>.</td>
    </tr>
    <tr>
      <td><code>Sources/ContainerHost/</code></td>
      <td>Puente Objective-C/C hacia <code>LiveContainerShared.framework</code>, punto de entrada <code>AppLoaderLiveProcessMain.m</code> y sondas LC-04 / LC-12.</td>
    </tr>
    <tr>
      <td><code>Sources/iLoaderIOSCore/</code></td>
      <td>Modelos puros, <code>RenewalPlanner</code>, <code>IpaCompatibilityReport</code>, <code>ProvisioningParser</code> y <code>ErrorTranslator</code> (testeables en Linux con <code>swift test</code>).</td>
    </tr>
    <tr>
      <td><code>Sources/iLoaderIOSApp/</code></td>
      <td>Interfaz SwiftUI (<strong>Apps</strong>, <strong>Instalar</strong>, <strong>Música</strong>, <strong>Cuenta</strong>, <strong>Ajustes</strong>), <code>KeychainStore</code> Split-Key AES-GCM y <code>BackgroundRenewalManager</code>.</td>
    </tr>
    <tr>
      <td><code>scripts/</code></td>
      <td>Scripts reproducibles de compilación desde Linux: <code>fetch-livecontainer-upstream.sh</code>, <code>build-rust-ios.sh</code>, <code>build-livecontainer-runtime.sh</code> y <code>build-ipa.sh</code>.</td>
    </tr>
    <tr>
      <td><code>samples/GuestProbe/</code></td>
      <td>App invitada SwiftUI propia sin DRM con contador persistente para validación física del modo Contenedor.</td>
    </tr>
    <tr>
      <td><code>docs/APPLOADER_GATES.md</code></td>
      <td>Matriz de aceptación <code>LC-01 .. LC-14</code> y registro cronológico de corridas físicas.</td>
    </tr>
  </table>

</details>

<details>
  <summary><strong>7. Estado de verificación en hardware físico (LC-01 .. LC-14)</strong></summary>
  <br />

  <table>
    <tr>
      <th align="left">Gate</th>
      <th align="left">Criterio</th>
      <th align="left">Estado</th>
    </tr>
    <tr>
      <td><code>LC-01</code></td>
      <td>Baseline nativa preservada y variante <code>NativeOnly</code> compilable</td>
      <td><strong>DEMONSTRATED</strong></td>
    </tr>
    <tr>
      <td><code>LC-02</code></td>
      <td>Compilación reproducible desde Linux del runtime unificado</td>
      <td><strong>DEMONSTRATED</strong></td>
    </tr>
    <tr>
      <td><code>LC-03</code></td>
      <td>Instalación USB de <code>AppLoader.ipa</code> en iPhone físico</td>
      <td><strong>DEMONSTRATED</strong></td>
    </tr>
    <tr>
      <td><code>LC-04</code></td>
      <td>Diagnóstico JIT-less (<code>dlopen(TestJITLess.dylib)</code> sin AMFI reject)</td>
      <td><strong>DEMONSTRATED</strong></td>
    </tr>
    <tr>
      <td><code>LC-05</code></td>
      <td>Aplicación invitada real ejecutada en modo Contenedor JIT-less</td>
      <td><strong>DEMONSTRATED</strong></td>
    </tr>
    <tr>
      <td><code>LC-08</code></td>
      <td>Datos de aplicación invitada preservados tras reiniciar AppLoader</td>
      <td><strong>DEMONSTRATED</strong></td>
    </tr>
    <tr>
      <td><code>LC-12</code></td>
      <td>Auditoría de aislamiento de credenciales (FS + Keychain bloqueados por kernel)</td>
      <td><strong>DEMONSTRATED</strong></td>
    </tr>
    <tr>
      <td><code>LC-06 / LC-07 / LC-13 / LC-14</code></td>
      <td>Cobertura de interfaz, guía operativa y cumplimiento AGPL-3.0</td>
      <td><strong>INFERRED</strong></td>
    </tr>
    <tr>
      <td><code>LC-09 / LC-10 / LC-11</code></td>
      <td>Supervivencia tras reinstalar encima y reconciliación tras renovación del host</td>
      <td><strong>NOT_DEMONSTRATED</strong></td>
    </tr>
  </table>

  <h4>Pruebas de la 0.7.0 en un iPhone 12 (iOS 18.7.8)</h4>
  <table>
    <tr>
      <th align="left">Prueba</th>
      <th align="left">Estado</th>
    </tr>
    <tr>
      <td>Dos apps contenidas vivas a la vez, una en AppLoader y otra en AppLoader 2</td>
      <td><strong>DEMONSTRATED</strong></td>
    </tr>
    <tr>
      <td>Volver a una app abierta conserva el mismo proceso, sin recargar</td>
      <td><strong>DEMONSTRATED</strong></td>
    </tr>
    <tr>
      <td>La música avanza al mismo ritmo durante 40 s con otra app delante</td>
      <td><strong>DEMONSTRATED</strong></td>
    </tr>
    <tr>
      <td>AppLoader 2 creada y firmada desde el propio iPhone, con los datos de cada app</td>
      <td><strong>DEMONSTRATED</strong></td>
    </tr>
    <tr>
      <td>Permisos de AppLoader 2 e iconos de Inicio después de reiniciar el iPhone</td>
      <td><strong>NOT_DEMONSTRATED</strong></td>
    </tr>
  </table>

  <p>Detalle completo, trazas AMFI y procedimiento de rollback en <a href="docs/APPLOADER_GATES.md"><code>docs/APPLOADER_GATES.md</code></a>.</p>

</details>

<details>
  <summary><strong>8. Solución de problemas frecuentes</strong></summary>
  <br />

  <table>
    <tr>
      <th align="left">Síntoma</th>
      <th align="left">Causa probable</th>
      <th align="left">Solución</th>
    </tr>
    <tr>
      <td><code>lockdownd</code> no responde al firmar o renovar</td>
      <td>Túnel loopback inactivo o Wi-Fi apagado</td>
      <td>Activa <strong>LocalDevVPN</strong> con Wi-Fi encendido (IP <code>10.7.0.1</code>) y repite <em>Ajustes → VPN local → Probar conexión</em>.</td>
    </tr>
    <tr>
      <td><code>LC-04</code> falla con firma inválida en dylib</td>
      <td>El perfil instalado no incluye el certificado usado por <code>rust-core</code></td>
      <td>Pulsa <strong>Sincronizar perfil JIT-less (misagent)</strong> en Ajustes y vuelve a ejecutar <em>Probar modo JIT-less (LC-04)</em>.</td>
    </tr>
    <tr>
      <td><code>redirect_uri_mismatch</code> al conectar YouTube OAuth</td>
      <td>El cliente OAuth en Google Cloud no autoriza el puerto fijo de callback</td>
      <td>Agrega exactamente <code>http://127.0.0.1:42813</code> en los URIs de redireccionamiento autorizados de tu cliente OAuth.</td>
    </tr>
    <tr>
      <td>Contenedor marcado como <em>Requiere refirma</em></td>
      <td>El certificado activo de tu equipo cambió o fue revocado</td>
      <td>Abre los detalles del contenedor en <kbd>Apps</kbd> y pulsa <strong>Refirmar</strong>; sus datos en <code>Data/Application/&lt;UUID&gt;</code> se conservan.</td>
    </tr>
    <tr>
      <td>No se puede actualizar, respaldar o eliminar una app contenida</td>
      <td>Está abierta en AppLoader 2</td>
      <td>Quita AppLoader 2 del selector de apps y repite la acción.</td>
    </tr>
  </table>

</details>

---

<a id="arquitectura"></a>
<a id="seguridad-y-licencia"></a>
<h2>Seguridad, uso autorizado y licencia</h2>

<ul>
  <li><strong>Sin elusión de DRM:</strong> AppLoader bloquea explícitamente archivos cifrados con FairPlay DRM (<code>LC_ENCRYPTION_INFO*</code> con <code>cryptid != 0</code>) en Rust, Swift y Objective-C. Utilízalo únicamente con aplicaciones propias o cuya ejecución esté autorizada.</li>
  <li><strong>Credenciales protegidas:</strong> las credenciales de Apple ID se almacenan mediante <em>Split-Key Envelope Encryption</em> (KEK en Keychain + llave de sellado y blob AES-256-GCM exclusivamente en <code>Documents/iLoaderIOS/</code>, inaccesible desde <code>LiveProcess.appex</code>).</li>
  <li><strong>Licencia AGPL-3.0:</strong> la variante unificada incorpora el runtime <a href="https://github.com/LiveContainer/LiveContainer">LiveContainer</a> (commit fijado <code>f7965ef8</code>) bajo <a href="LICENSE">GNU Affero General Public License v3.0</a>. Consulta la atribución completa y obligaciones de cada componente en <a href="THIRD_PARTY_NOTICES.md"><code>THIRD_PARTY_NOTICES.md</code></a>.</li>
</ul>

<div align="center">
  <br />
  <sub>
    <a href="GUIA.md">Guía de operación (GUIA.md)</a> &nbsp;&middot;&nbsp;
    <a href="docs/APPLOADER_GATES.md">Matriz de gates (APPLOADER_GATES.md)</a> &nbsp;&middot;&nbsp;
    <a href="THIRD_PARTY_NOTICES.md">Third-Party Notices</a> &nbsp;&middot;&nbsp;
    <a href="LICENSE">AGPL-3.0 License</a>
  </sub>
</div>
