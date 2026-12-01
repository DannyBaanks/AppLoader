# Guía de uso — iLoaderIOS

Esta guía explica cómo instalar y usar **iLoaderIOS** en tu iPhone para firmar e instalar archivos `.ipa` sin depender de una computadora cada 7 días.

## 1. Instalación inicial (una sola vez desde PC)

Como cualquier app de sideloading en iOS (igual que SideStore o AltStore), la primera instalación de `iLoaderIOS.ipa` se hace desde tu PC por USB:

1. Compila el `.ipa` en Linux:
   ```bash
   ./scripts/build-ipa.sh
   ```
2. Instala `xtool/iLoaderIOS.ipa` en tu iPhone usando `iLoader` desktop, `xtool dev`, o `ideviceinstaller`.
3. En tu iPhone, ve a **Ajustes → General → VPN y gestión de dispositivos** y confía en tu perfil de desarrollador.
4. Asegúrate de tener activado el **Modo de desarrollador** en **Ajustes → Privacidad y seguridad → Modo de desarrollador**.

## 2. Preparar el emparejamiento sin PC (estilo SideStore)

Para que el iPhone pueda hablar consigo mismo por red local (`lockdownd` / `installation_proxy`):

1. Genera tu archivo `.mobiledevicepairing` una sola vez en tu PC con tu iPhone conectado por USB (usando `idevice_pair` o `iLoader` desktop) y envíalo a la app **Archivos** del iPhone.
2. Instala **StosVPN** (o un perfil de **WireGuard** loopback apuntando a `10.7.0.1`) en tu iPhone.
3. Abre **iLoaderIOS → Ajustes**:
   - Pulsa **Importar archivo pairing** y selecciona tu `.mobiledevicepairing`.
   - Verifica que **IP del iPhone** esté en `10.7.0.1` (o la IP de tu túnel local).
   - Activa StosVPN/WireGuard y pulsa **Probar conexión con lockdownd**. Debe mostrar el nombre, modelo y versión de iOS de tu iPhone.

## 3. Iniciar sesión con tu Apple ID

1. Ve a la pestaña **Cuenta**.
2. Selecciona un servidor **Anisette v3** (por defecto `https://mac-ani.jkcoxson.com`, o `https://ani.iloader.app` / `https://new.ani.sidestore.io`).
3. Introduce tu correo y contraseña de Apple ID y pulsa **Iniciar sesión**.
4. Si tu cuenta tiene 2FA, aparecerá una hoja nativa para introducir el código de 6 dígitos.
5. Una vez iniciada la sesión, puedes consultar/revocar tus certificados y revisar tu cupo semanal de App IDs.

## 4. Firmar, instalar y refrescar IPAs

- **Instalar en este iPhone:** En la pestaña **Instalar**, elige un `.ipa` desde Archivos, revisa sus metadatos (`Bundle ID`, versión, iOS mínimo) y pulsa **Firmar e instalar en este iPhone**.
- **Solo firmar y exportar:** Si solo quieres el `.ipa` firmado para compartirlo o guardarlo, pulsa **Solo firmar y exportar .ipa** y luego **Compartir / Guardar IPA firmado**.
- **Refrescar cada 7 días:** En la pestaña **Apps**, verás los días restantes de cada app instalada. Con StosVPN activo, pulsa **Refrescar** para volver a firmarla e instalarla en 1 toque.

## Solución de problemas frecuentes

- **Error al conectar con `10.7.0.1`:** Verifica que StosVPN o WireGuard esté activo en la barra de estado y que tu `.mobiledevicepairing` corresponda a ese mismo iPhone.
- **Límite máximo de certificados:** Activa **Revocar certificado viejo automáticamente** en Cuenta, o revoca uno manualmente en la sección **Certificados**.
- **Error de Anisette:** Cambia a otro preset de servidor Anisette en Cuenta y pulsa **Reiniciar datos de Anisette**.
