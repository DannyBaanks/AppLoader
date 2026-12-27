# isideload 0.5.2 · AppLoader

Base MIT de [nab138/isideload](https://github.com/nab138/isideload/tree/326e56229d0727cb6e7b34c8cf03e37e2cd3e17d/isideload), distribuida por crates.io. SHA-256 del paquete original `7cab6348bffd8f32c9358b80c8723bc1da45ad97b0c1f30a1533ade22d4d9496`.

AppLoader conserva el firmador Mach-O y la gestión de extensiones de esta copia local. Para el inicio de sesión y Anisette, `src/lib.rs` importa los módulos de `isideload 1.0.2` mediante el alias `isideload_login`. Las fuentes locales de `src/auth` y `src/anisette` quedan fuera de la compilación.

Desde `rust-core`, ejecuta `cargo test --locked --lib`. Las pruebas locales no requieren una cuenta de Apple. La verificación del inicio de sesión con Apple se realiza en el dispositivo.
