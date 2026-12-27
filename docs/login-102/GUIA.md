# AppLoader con inicio de sesión 1.0.2

En iLoader Music, selecciona tu iPhone y elige **Importar IPA**. El archivo de esta compilación local es `xtool/AppLoader-login-1.0.2.ipa`. Es una IPA sin firmar.

**Usa la misma cuenta y el mismo equipo de desarrollo de la instalación existente.** Si aparece una solicitud para revocar certificados o eliminar la app, detente y revisa tus instalaciones antes de continuar.

1. En el iPhone, abre AppLoader y ve a Ajustes → Cuenta Apple.
2. En Opciones avanzadas puedes elegir **iLoader (ani.iloader.app)**, el servidor usado en la prueba de escritorio. El cambio de motor conserva el servidor que ya tenías seleccionado.
3. Comprueba si aparece la cuenta o inicia sesión una vez. Introduce el código de verificación solo en la app.
4. Si aparece la cuenta, comprueba que AppLoader pueda consultar el equipo de desarrollo. Esta prueba termina ahí. La renovación y la instalación de otras apps son pruebas independientes.

Si aparece −29004 en la solicitud inicial, anota la etapa y el código. Evita compartir registros completos o credenciales. No hace falta reiniciar Anisette para comprobar la versión.

## Qué se actualizó

El login y Anisette usan el paquete publicado `isideload 1.0.2`. El código local de firma 0.5.2 conserva el ajuste de memoria, la gestión de extensiones y el firmador Mach-O de AppLoader. Los módulos locales antiguos de autenticación y sus pruebas de identidad quedaron fuera de la compilación. La aplicación conserva su identificador y su número de versión. Esta IPA omite las credenciales opcionales de YouTube.

Desde la raíz del proyecto, estas comprobaciones se ejecutan sin una cuenta de Apple.

```bash
swift test
cd rust-core
ILOADER_YT_OAUTH_CREDENTIALS_FILE=/dev/null cargo test --locked --lib
cargo tree --locked --target aarch64-apple-ios -i isideload@1.0.2
```

Al generar una IPA con el proceso habitual, vuelve a compilar la biblioteca Rust con `REBUILD_RUST=1`. La biblioteca estática de una compilación anterior puede seguir en el directorio de salida.
