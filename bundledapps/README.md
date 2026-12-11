# Apps incluidas (bundled)

IPAs que viajan **dentro del `.app` de AppLoader** (los inyecta `scripts/build-ipa.sh`
al empaquetar) y que el propio AppLoader puede firmar, instalar, restaurar y renovar
**on-device** sin PC, con la misma identidad que deja el daemon de la PC.

## WDA-unsigned.ipa

| Campo | Valor |
|---|---|
| Origen | `~/.local/share/iphone-control/wda/WDA-unsigned.ipa` (cache de ictl-sign, iphone-control) |
| SHA-256 | `cc6cebffd2e30579962ffde1294c724559f50ae15e8f1a9908ec1180ae952076` |
| Copiado | 2026-12-11 |
| Bundle ID (sin firmar) | `com.facebook.WebDriverAgentRunner.xctrunner` |
| Tamaño | 1.1 MB |
| Version | 1.0 (build 1), MinimumOSVersion 13.0 |

**Qué es:** WebDriverAgentRunner-Runner, el servidor de UI-automation que usa
iphone-control (daemon de la PC) para controlar el iPhone vía `iphone_*` MCP.

**Por qué va sin firmar:** AppLoader la firma on-device con el certificado activo
del team (`isideload` registra `{bundle}.{team}` =
`com.facebook.WebDriverAgentRunner.xctrunner.P6WK54T96J`). Nunca se instala tal cual.

**Convención de identidad:** `{bundle}.{team}` — la MISMA que usa el daemon. Cualquier
de las dos vías (PC o AppLoader) instala/reinstala sobre la misma app, conservando datos
y manteniendo compatible el lanzamiento vía XCTest de iphone-control.

**Cómo regenerarla** (si cambia la versión de WDA del daemon):
```bash
#iphone-control genera su cache en ~/.local/share/iphone-control/wda/
#   WDA-unsigned.ipa (plantilla sin firmar) y WDA-signed.ipa
cp ~/.local/share/iphone-control/wda/WDA-unsigned.ipa bundledapps/WDA-unsigned.ipa
sha256sum bundledapps/WDA-unsigned.ipa   # actualiza la tabla de arriba
./scripts/build-ipa.sh
```

## Reglas

- Solo IPAs **sin firmar** y **propias** (procedencia documentada arriba).
- Una entrada por app; actualiza la tabla (hash + fecha) en cada cambio.
- `Sources/iLoaderIOSCore/BundledAppCatalog.swift` debe declarar cada archivo que viva aquí.
