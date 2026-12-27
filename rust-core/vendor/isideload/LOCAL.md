# isideload 0.5.2 · AppLoader

Base MIT de [nab138/isideload](https://github.com/nab138/isideload/tree/326e56229d0727cb6e7b34c8cf03e37e2cd3e17d/isideload), distribuida por crates.io. SHA-256 del paquete original `7cab6348bffd8f32c9358b80c8723bc1da45ad97b0c1f30a1533ade22d4d9496`.

Se adaptaron los cambios [476ca113d5](https://github.com/nab138/isideload/commit/476ca113d5) y [d5c6e65d76](https://github.com/nab138/isideload/commit/d5c6e65d76) para que el nombre declarado en los datos de inicio de sesión coincida con el de las cabeceras de GrandSlam. Esta compilación declara **AppLoader** y **dev.isyco.iloaderios**. Se mantienen la API de firma de 0.5.2 y el almacenamiento existente. No se rota la identidad ni se reintenta un rechazo de credenciales.

Desde el directorio que contiene el Cargo.toml de la aplicación, ejecuta `cargo test --locked -p isideload --lib client_identity`. La prueba construye datos ficticios en memoria. La aceptación por Apple requiere una prueba interactiva separada.
