
#!/bin/bash

# ==========================================
# CONFIGURACIÓN
# ==========================================

TOKEN="${CIVITAI_TOKEN}"
URL="$1"

# ==========================================
# VALIDACIONES
# ==========================================

if [[ -z "$URL" || -z "$TOKEN" ]]; then
    echo "Uso: civitai URL"
    echo "Comprueba CIVITAI_TOKEN."
    exit 1
fi

for cmd in curl python3; do
    command -v "$cmd" >/dev/null 2>&1 || {
        echo "Falta instalar $cmd"
        exit 1
    }
done

# ==========================================
# EXTRAER ID Y FILEID
# ==========================================

readarray -t IDS < <(python3 -c '
import sys, urllib.parse, re
u=urllib.parse.urlparse(sys.argv[1])
m=re.search(r"/api/download/models/(\d+)",u.path)
q=urllib.parse.parse_qs(u.query)
print(m.group(1) if m else "")
print(q.get("fileId",[""])[0])
' "$URL")

VERSION_ID="${IDS[0]}"
FILE_ID="${IDS[1]}"

if [[ -z "$VERSION_ID" || -z "$FILE_ID" ]]; then
    echo "No se pudo identificar la versión o el archivo."
    exit 1
fi

# ==========================================
# CONSULTAR API
# ==========================================

echo "Consultando Civitai..."

JSON=$(curl -fsSL \
    -H "Authorization: Bearer $TOKEN" \
    "https://civitai.com/api/v1/model-versions/$VERSION_ID") || {
    echo "Error consultando Civitai."
    exit 1
}

# ==========================================
# OBTENER NOMBRE ORIGINAL
# ==========================================

NOMBRE=$(python3 -c '
import json,sys
data=json.load(sys.stdin)
fid=sys.argv[1]
for f in data.get("files",[]):
    if str(f.get("id")) == fid:
        print(f.get("name",""))
        break
' "$FILE_ID" <<< "$JSON")

if [[ -z "$NOMBRE" ]]; then
    echo "No se encontró el archivo solicitado."
    exit 1
fi

# ==========================================
# COMPROBAR EXISTENCIA
# ==========================================

if [[ -f "$NOMBRE" ]]; then
    echo "El archivo ya existe: $NOMBRE"
    exit 0
fi

# ==========================================
# DESCARGAR
# ==========================================

echo "Archivo: $NOMBRE"
echo "Descargando..."

TEMP=$(mktemp) || exit 1
trap 'rm -f "$TEMP"' EXIT

HTTP=$(curl -sS -L \
    -H "Authorization: Bearer $TOKEN" \
    -o "$TEMP" \
    -w '%{http_code}' \
    "$URL")

if [[ "$HTTP" != "200" ]]; then
    echo "Error de descarga. HTTP $HTTP"
    exit 1
fi

mv "$TEMP" "$NOMBRE"

echo "Descarga completada: $NOMBRE"
