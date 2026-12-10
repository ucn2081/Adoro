#!/bin/bash

# ==========================================
# CONFIGURACIÓN DE ARIA2
# ==========================================

apt install aria2 -y

aria2() {
    local url="$1"
    local nombre="${url%%\?*}"
    nombre="${nombre##*/}"

    echo "Descargando: $nombre"

    command aria2c \
        -x 16 \
        -s 16 \
        -k 1M \
        --out="$nombre" \
        "$url"
}

# ==========================================
# DIRECTORIO DE DESCARGA
# ==========================================

mkdir -p "$HOME/Modelos"
cd "$HOME/Modelos" || exit 1

# ==========================================
# DESCARGA DE LOS CUATRO ARCHIVOS
# ==========================================

cd /workspace/ComfyUI/models/diffusion_models
aria2 https://huggingface.co/OliviaRossi/Minimax-h3_Singularity-x-10Eros-Max_PRISM/resolve/main/Minimax-h3_Singularity_x_10Eros-Max_PRISM_int8.safetensors

cd /workspace/ComfyUI/models/clip
aria2 https://huggingface.co/Winnougan/Comfy-Qwen3-VL-INT8/resolve/main/qwen3vl_4b_int8_convrot.safetensors




echo "=========================================="
echo "TODAS LAS DESCARGAS HAN FINALIZADO"
echo "=========================================="