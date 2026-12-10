
#!/bin/bash

# ==========================================
# INSTALAR ARIA2 SI NO EXISTE
# ==========================================

if ! command -v aria2c >/dev/null 2>&1; then
    echo "aria2c no está instalado. Instalando..."

    if command -v apt-get >/dev/null 2>&1; then
        apt-get update && apt-get install -y aria2

    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y aria2

    elif command -v pacman >/dev/null 2>&1; then
        pacman -Sy --noconfirm aria2

    elif command -v apk >/dev/null 2>&1; then
        apk add aria2

    else
        echo "Error: no se reconoce el gestor de paquetes."
        exit 1
    fi

    if ! command -v aria2c >/dev/null 2>&1; then
        echo "Error: no se pudo instalar aria2."
        exit 1
    fi
fi

# ==========================================
# VALIDAR URL
# ==========================================

url="$1"

if [[ -z "$url" ]]; then
    echo "Uso: aria2 URL"
    exit 1
fi

# ==========================================
# OBTENER NOMBRE
# ==========================================

nombre="${url%%\?*}"
nombre="${nombre##*/}"

if [[ -z "$nombre" ]]; then
    echo "Error: no se pudo obtener el nombre."
    exit 1
fi

# ==========================================
# COMPROBAR EXISTENCIA
# ==========================================

if [[ -f "$nombre" ]]; then
    echo "El archivo ya existe: $nombre"
    exit 0
fi

# ==========================================
# DESCARGAR
# ==========================================

echo "Descargando: $nombre"

exec aria2c \
    -c \
    -x 16 \
    -s 16 \
    -k 1M \
    --out="$nombre" \
    "$url"
