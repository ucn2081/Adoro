
#!/bin/bash

# =====================================
# CONFIGURACIÓN
# =====================================

TOKEN="9ffbafa226d031653b7ea196c6334fe0"

# =====================================
# VALIDAR ARGUMENTOS
# =====================================

url="$1"

if [[ -z "$url" ]]; then
    echo "Uso: civitai URL"
    exit 1
fi

if [[ ! "$url" =~ ^https?:// ]]; then
    echo "Error: URL no válida."
    exit 1
fi

# =====================================
# OBTENER NOMBRE ORIGINAL
# =====================================

nombre=$(curl -fsSLI \
    -H "Authorization: Bearer $TOKEN" \
    "$url" 2>/dev/null |
    grep -i '^content-disposition:' |
    sed -E 's/.*filename="?([^";]+)"?.*/\1/' |
    tr -d '\r')

if [[ -z "$nombre" ]]; then
    echo "Error: no se pudo obtener el nombre del archivo."
    exit 1
fi

# =====================================
# COMPROBAR EXISTENCIA
# =====================================

if [[ -f "$nombre" ]]; then
    echo "El archivo ya existe: $nombre"
    exit 0
fi

# =====================================
# DESCARGAR
# =====================================

echo "Descargando: $nombre"

exec aria2c \
    -c \
    -x 16 \
    -s 16 \
    -k 1M \
    --header="Authorization: Bearer $TOKEN" \
    --out="$nombre" \
    "$url"
