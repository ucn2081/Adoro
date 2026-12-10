
#!/bin/bash

# ==========================================
# CONFIGURACIÓN
# ==========================================

TOKEN="${CIVITAI_TOKEN}"
url="$1"

# ==========================================
# VALIDACIONES
# ==========================================

if [[ -z "$url" ]]; then
    echo "Uso: civitai URL"
    exit 1
fi

if [[ -z "$TOKEN" ]]; then
    echo "Error: CIVITAI_TOKEN no está configurado."
    exit 1
fi

for cmd in curl aria2c python3; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "Error: falta instalar $cmd"
        exit 1
    fi
done

# ==========================================
# EXTRAER ID DE VERSIÓN
# ==========================================

version_id=$(echo "$url" |
    sed -nE 's#.*api/download/models/([0-9]+).*#\1#p')

if [[ -z "$version_id" ]]; then
    echo "Error: no se pudo extraer el ID de versión."
    exit 1
fi

echo "Versión Civitai: $version_id"

# ==========================================
# CONSULTAR API
# ==========================================

echo "Consultando información del modelo..."

json=$(curl -fsSL \
    -H "Authorization: Bearer $TOKEN" \
    "https://civitai.com/api/v1/model-versions/$version_id") || {
        echo "Error consultando la API de Civitai."
        exit 1
    }

# ==========================================
# OBTENER NOMBRE ORIGINAL
# ==========================================

nombre=$(python3 -c '
import json,sys
data=json.load(sys.stdin)
files=data.get("files",[])
primary=next((f for f in files if f.get("primary")), None)
if primary is None and files:
    primary=files[0]
if primary:
    print(primary.get("name",""))
' <<< "$json")

if [[ -z "$nombre" ]]; then
    echo "Error: la API no devolvió el nombre del archivo."
    exit 1
fi

echo "Nombre original: $nombre"

# ==========================================
# COMPROBAR EXISTENCIA
# ==========================================

if [[ -f "$nombre" ]]; then
    echo "El archivo ya existe: $nombre"
    exit 0
fi

# ==========================================
# OBTENER URL DE DESCARGA
# ==========================================

download_url=$(python3 -c '
import json,sys
data=json.load(sys.stdin)
files=data.get("files",[])
primary=next((f for f in files if f.get("primary")), None)
if primary is None and files:
    primary=files[0]
if primary:
    print(primary.get("downloadUrl",""))
' <<< "$json")

if [[ -z "$download_url" ]]; then
    echo "No se encontró la URL de descarga."
    exit 1
fi

# ==========================================
# DESCARGAR
# ==========================================

echo "Iniciando descarga..."

exec aria2c \
    -c \
    -x 16 \
    -s 16 \
    -k 1M \
    --out="$nombre" \
    "$download_url"
