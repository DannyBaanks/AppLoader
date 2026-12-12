#!/usr/bin/env bash
# Comparte la identidad de firma del daemon de iphone-control (PC) con AppLoader (iPhone).
#
# Por qué: una cuenta Apple gratis admite 2 certificados de desarrollo. Con el daemon,
# iloader y AppLoader cada uno pedía el suyo y se revocaban entre sí (WDA dejaba de abrir).
# Con esto AppLoader usa la MISMA llave y el mismo nombre de máquina que el daemon
# («AltStore», plume), así que isideload encuentra el certificado del daemon y no crea otro.
#
# Qué hace: copia por USB (house_arrest, contenedor completo; --documents no sirve) a
#   Documents/iLoaderIOS/rust-storage/shared_identity/{key.pem,machine_name.txt}
# AppLoader la adopta en el siguiente inicio de sesión (Cuenta → cerrar sesión → entrar).
# La llave nunca se imprime. La propia de AppLoader se conserva en el teléfono como key.own.
#
# Uso: scripts/share-identity.sh [bundle_id]   (por defecto dev.isyco.iloaderios.<TEAM>)
set -euo pipefail

DATA_DIR="${ICTL_DATA_DIR:-$HOME/.local/share/iphone-control}"
KEYS_DIR="$DATA_DIR/account/keys"
MACHINE_NAME="${SHARED_MACHINE_NAME:-AltStore}"   # plume_core MACHINE_NAME (ictl-sign pasa None)

mapfile -t teams < <(find "$KEYS_DIR" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null)
if [[ ${#teams[@]} -ne 1 ]]; then
    echo "ERROR: se esperaba un solo team en $KEYS_DIR, hay ${#teams[@]}: ${teams[*]:-ninguno}" >&2
    exit 1
fi
TEAM="${teams[0]}"
KEY="$KEYS_DIR/$TEAM/key.pem"
[[ -f "$KEY" ]] || { echo "ERROR: falta $KEY (inicia sesión con iphone-control login)" >&2; exit 1; }
head -1 "$KEY" | grep -qx -- '-----BEGIN PRIVATE KEY-----' \
    || { echo "ERROR: $KEY no es PKCS#8 PEM" >&2; exit 1; }

BUNDLE_ID="${1:-dev.isyco.iloaderios.$TEAM}"
command -v pymobiledevice3 >/dev/null || { echo "ERROR: falta pymobiledevice3" >&2; exit 1; }

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
chmod 700 "$STAGE"
mkdir -p "$STAGE/shared_identity"
install -m 600 "$KEY" "$STAGE/shared_identity/key.pem"
printf '%s\n' "$MACHINE_NAME" > "$STAGE/shared_identity/machine_name.txt"

echo "==> team $TEAM, máquina «$MACHINE_NAME» → $BUNDLE_ID"
pymobiledevice3 apps push "$BUNDLE_ID" "$STAGE/shared_identity" "/Documents/iLoaderIOS/rust-storage/"
echo "==> listo. En AppLoader: Cuenta → cerrar sesión → iniciar sesión, para adoptarla."
