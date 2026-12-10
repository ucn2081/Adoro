#!/usr/bin/env bash
#
# Instalación + compilación de llama-cpp-python con soporte CUDA garantizado.
# Diseñado para contenedores vast.ai (Ubuntu). Falla explícitamente si CUDA
# no queda realmente compilado, en vez de caer silenciosamente a CPU-only.
#
# Uso:
#   REPO_URL=https://github.com/JamePeng/llama-cpp-python \
#   REPO_REF=v0.3.48 \
#   bash install_llama_cpp_cuda.sh
#
set -euo pipefail

REPO_URL="${REPO_URL:-https://github.com/JamePeng/llama-cpp-python}"
REPO_REF="${REPO_REF:-main}"
BUILD_DIR="${BUILD_DIR:-/opt/llama-cpp-python}"
WHEEL_DIR="${WHEEL_DIR:-/output/wheels}"
VENV_DIR="${VENV_DIR:-/opt/venvs/llama-cpp-cuda}"
# Por defecto NO se crea un venv propio: se reutiliza el entorno que ya
# trae el contenedor de vast.ai (normalmente /venv/main, activado por
# defecto al conectar por SSH) o, si no existe, el python3 del sistema.
# Si de verdad quieres un venv aislado para esta instalación, pasa
# CREATE_VENV=1 al invocar el script.
CREATE_VENV="${CREATE_VENV:-0}"
# Por defecto la salida es silenciosa: apt y la compilación se registran
# en BUILD_LOG y solo se muestran en pantalla si algo falla. Pasa
# VERBOSE=1 si quieres ver todo el detalle en tiempo real (útil para
# depurar un fallo de compilación).
VERBOSE="${VERBOSE:-0}"
BUILD_LOG="${BUILD_LOG:-/tmp/llama-cpp-cuda-build.log}"
: > "$BUILD_LOG"

if [ "$VERBOSE" -eq 1 ]; then
  APT_FLAGS=(-y)
else
  APT_FLAGS=(-y -qq -o=Dpkg::Use-Pty=0)
fi

log()  { echo -e "\n[$(date +%H:%M:%S)] $*"; }
die()  {
  echo -e "\n[ERROR] $*" >&2
  if [ -s "$BUILD_LOG" ]; then
    echo "---- Últimas líneas de $BUILD_LOG (log completo en esa ruta) ----" >&2
    tail -n 60 "$BUILD_LOG" >&2
  fi
  exit 1
}

# ---------------------------------------------------------------------------
# 0. Resolver conflictos de fuentes apt del repo CUDA de NVIDIA
# ---------------------------------------------------------------------------
# Algunas imágenes de vast.ai ya traen el repo de CUDA configurado con su
# propio keyring (p.ej. /usr/share/keyrings/nvidia-cuda.gpg). Si en algún
# momento (esta u otra ejecución previa) se instaló también el paquete
# cuda-keyring oficial, este añade OTRA fuente para la misma URL con un
# Signed-By distinto (cuda-archive-keyring.gpg), y apt-get falla con
# "Conflicting values set for option Signed-By" en CUALQUIER comando apt,
# incluido el primer "apt-get install" — por eso esto se resuelve aquí,
# antes de que el script ejecute ningún apt-get.
resolve_duplicate_cuda_apt_source() {
  local NVIDIA_CUDA_HOST="developer.download.nvidia.com/compute/cuda/repos"
  local files
  files="$(grep -RlsF "$NVIDIA_CUDA_HOST" /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources 2>/dev/null || true)"
  [ -n "$files" ] || return 0

  local n_files
  n_files="$(echo "$files" | grep -c .)"
  if [ "$n_files" -gt 1 ]; then
    log "Detectadas ${n_files} fuentes apt distintas para el repo CUDA de NVIDIA (conflicto de Signed-By). Eliminando las añadidas por el paquete cuda-keyring y conservando la de la imagen base..."
    echo "$files" | grep -E '/cuda-[^/]*-x86_64\.(list|sources)$' | while read -r f; do
      log "Eliminando fuente apt duplicada: $f"
      rm -f "$f"
    done
  fi
}
resolve_duplicate_cuda_apt_source

# ---------------------------------------------------------------------------
# 1. Comprobar GPU y driver NVIDIA (host)
# ---------------------------------------------------------------------------
log "1/9 Comprobando GPU y driver NVIDIA"
command -v nvidia-smi >/dev/null 2>&1 || die "nvidia-smi no encontrado: no hay driver NVIDIA expuesto al contenedor. En vast.ai, elige una imagen/instancia con GPU y runtime nvidia."
nvidia-smi --query-gpu=name,driver_version,memory.total --format=csv,noheader \
  || die "nvidia-smi falló: revisa que el contenedor se lanzó con --gpus all / runtime nvidia."

NUM_GPUS="$(nvidia-smi --query-gpu=name --format=csv,noheader | wc -l)"
log "GPUs detectadas: ${NUM_GPUS}"

# ---------------------------------------------------------------------------
# 2. Comprobar / instalar CUDA toolkit (nvcc) y verificar cuBLAS
# ---------------------------------------------------------------------------
log "2/9 Comprobando CUDA toolkit (nvcc) y cuBLAS"
NEEDED_APT_UPDATE=1

# Idempotente: configura el repo/keyring de NVIDIA si aún no está presente.
# Se separa en función porque puede hacer falta tanto si falta nvcc como
# si nvcc existe pero faltan librerías de desarrollo (p.ej. libcublas).
ensure_cuda_apt_repo() {
  resolve_duplicate_cuda_apt_source

  # Solo se instala lo que realmente falte. En la inmensa mayoría de
  # imágenes (incluidas las de vast.ai) wget, gnupg y ca-certificates ya
  # están presentes -- de hecho ca-certificates es necesario para que
  # funcionen pip/apt por HTTPS, así que si faltara ya habrías tenido
  # fallos antes en cualquier instalación por pip. Evitamos así una
  # llamada a apt-get innecesaria.
  local MISSING_PKGS=()
  command -v wget >/dev/null 2>&1 || MISSING_PKGS+=(wget)
  command -v gpg  >/dev/null 2>&1 || MISSING_PKGS+=(gnupg)
  [ -d /etc/ssl/certs ] && [ -n "$(ls -A /etc/ssl/certs 2>/dev/null)" ] || MISSING_PKGS+=(ca-certificates)
  if [ "${#MISSING_PKGS[@]}" -gt 0 ]; then
    log "Instalando dependencias que faltan para configurar el repo CUDA: ${MISSING_PKGS[*]}"
    apt-get "${APT_FLAGS[@]}" install --no-install-recommends "${MISSING_PKGS[@]}" >> "$BUILD_LOG" 2>&1
  fi

  local NVIDIA_CUDA_HOST="developer.download.nvidia.com/compute/cuda/repos"

  # Si el repo de CUDA de NVIDIA ya está configurado (p.ej. porque la
  # imagen base de vast.ai lo trae con su propio keyring), NO instalamos
  # el paquete cuda-keyring: añadiría una segunda fuente para la misma
  # URL con un Signed-By distinto.
  if grep -RqsF "$NVIDIA_CUDA_HOST" /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources 2>/dev/null; then
    log "Repositorio CUDA de NVIDIA ya configurado en el sistema; no se añade una fuente nueva."
  elif ! dpkg -l 2>/dev/null | grep -q '^ii.*cuda-keyring'; then
    local UBUNTU_CODENAME KEYRING_DEB
    UBUNTU_CODENAME="$(. /etc/os-release && echo "${VERSION_ID//./}")"
    KEYRING_DEB="cuda-keyring_1.1-1_all.deb"
    wget -q "https://developer.download.nvidia.com/compute/cuda/repos/ubuntu${UBUNTU_CODENAME}/x86_64/${KEYRING_DEB}" -O /tmp/${KEYRING_DEB} \
      || die "No se pudo descargar el keyring de CUDA para Ubuntu ${UBUNTU_CODENAME}. Instala manualmente el toolkit."
    dpkg -i /tmp/${KEYRING_DEB}
  fi

  if ! apt-get "${APT_FLAGS[@]}" update >> "$BUILD_LOG" 2>&1; then
    log "apt-get update falló. Intentando reparar eliminando fuentes CUDA duplicadas y reintentando..."
    resolve_duplicate_cuda_apt_source
    rm -f /etc/apt/sources.list.d/cuda-*-x86_64.list
    apt-get "${APT_FLAGS[@]}" update >> "$BUILD_LOG" 2>&1 \
      || die "apt-get update sigue fallando tras eliminar posibles fuentes CUDA duplicadas. Revisa manualmente /etc/apt/sources.list.d/ en busca de entradas repetidas para developer.download.nvidia.com con distinto Signed-By, y deja solo una."
  fi
  NEEDED_APT_UPDATE=0
}

if ! command -v nvcc >/dev/null 2>&1; then
  for CUDA_PATH in /usr/local/cuda /usr/local/cuda-*; do
    [ -x "$CUDA_PATH/bin/nvcc" ] && export PATH="$CUDA_PATH/bin:$PATH" && break
  done
fi

if ! command -v nvcc >/dev/null 2>&1; then
  log "nvcc no encontrado, instalando cuda-toolkit vía apt"
  ensure_cuda_apt_repo
  apt-get "${APT_FLAGS[@]}" install --no-install-recommends cuda-toolkit-12-6 >> "$BUILD_LOG" 2>&1 \
    || die "Fallo instalando cuda-toolkit vía apt."
  export PATH="/usr/local/cuda/bin:$PATH"
fi

command -v nvcc >/dev/null 2>&1 || die "nvcc sigue sin estar disponible tras el intento de instalación."
nvcc --version | grep -i release

CUDA_HOME="$(dirname "$(dirname "$(readlink -f "$(command -v nvcc)")")")"
log "CUDA_HOME detectado: ${CUDA_HOME}"

CUDA_VER_FULL="$(nvcc --version | grep -oP 'release \K[0-9]+\.[0-9]+')"
CUDA_MAJOR="${CUDA_VER_FULL%%.*}"
CUDA_MINOR="${CUDA_VER_FULL##*.}"
log "Versión CUDA detectada por nvcc: ${CUDA_VER_FULL}"

# Verificación clave: nvcc puede existir (heredado de la imagen base) sin
# que cuBLAS esté instalada, lo cual hace que CMake encuentre el toolkit
# pero falle después al enlazar el target CUDA::cublas (síntoma típico:
# "Target ggml-cuda links to CUDA::cublas but the target was not found").
if ! find "$CUDA_HOME" -name "libcublas.so*" 2>/dev/null | grep -q .; then
  log "libcublas no encontrada en ${CUDA_HOME}: instalando paquetes de desarrollo de CUDA ${CUDA_MAJOR}.${CUDA_MINOR}"
  ensure_cuda_apt_repo
  if ! apt-get "${APT_FLAGS[@]}" install --no-install-recommends "cuda-toolkit-${CUDA_MAJOR}-${CUDA_MINOR}" >> "$BUILD_LOG" 2>&1; then
    log "No se encontró cuda-toolkit-${CUDA_MAJOR}-${CUDA_MINOR} exacto, probando paquete de cuBLAS dev específico"
    apt-get "${APT_FLAGS[@]}" install --no-install-recommends "libcublas-dev-${CUDA_MAJOR}-${CUDA_MINOR}" >> "$BUILD_LOG" 2>&1 \
      || die "No se pudo instalar cuBLAS dev para CUDA ${CUDA_MAJOR}.${CUDA_MINOR}. Revisa si el repo de NVIDIA para tu Ubuntu ofrece esa versión exacta, o instala manualmente libcublas-dev acorde a tu CUDA."
  fi
  find "$CUDA_HOME" -name "libcublas.so*" 2>/dev/null | grep -q . \
    || die "Tras instalar, libcublas.so sigue sin aparecer en ${CUDA_HOME}. Revisa la instalación de CUDA manualmente (puede que el repo de NVIDIA no tenga tu versión exacta; considera fijar una versión de CUDA disponible con CUDA_TOOLKIT_VERSION)."
fi
log "cuBLAS verificada correctamente en ${CUDA_HOME}"

# ---------------------------------------------------------------------------
# 3. Dependencias de compilación
# ---------------------------------------------------------------------------
log "3/9 Instalando dependencias de build"
[ "$NEEDED_APT_UPDATE" -eq 1 ] && apt-get "${APT_FLAGS[@]}" update >> "$BUILD_LOG" 2>&1
apt-get "${APT_FLAGS[@]}" install --no-install-recommends \
  build-essential cmake ninja-build git \
  python3-dev python3-venv python3-pip pkg-config \
  >> "$BUILD_LOG" 2>&1 \
  || die "Fallo instalando dependencias del sistema."

# ---------------------------------------------------------------------------
# 4. Crear entorno virtual real (evita ensuciar el Python del sistema)
# ---------------------------------------------------------------------------
if [ "$CREATE_VENV" -eq 1 ]; then
  log "4/9 Creando entorno virtual en ${VENV_DIR}"
  python3 -m venv "$VENV_DIR"
  VENV_PY="$VENV_DIR/bin/python"
elif [ -x "/venv/main/bin/python" ]; then
  log "4/9 Reutilizando el entorno por defecto de vast.ai en /venv/main"
  VENV_PY="/venv/main/bin/python"
else
  log "4/9 No se encontró /venv/main; usando python3 del sistema"
  VENV_PY="$(command -v python3)"
fi

"$VENV_PY" -m pip install --upgrade pip setuptools wheel scikit-build-core cmake ninja \
  >> "$BUILD_LOG" 2>&1 \
  || die "Fallo actualizando herramientas de build de Python."

# ---------------------------------------------------------------------------
# 5. Clonar el repositorio
# ---------------------------------------------------------------------------
log "5/9 Clonando ${REPO_URL} (${REPO_REF})"
if [ -d "$BUILD_DIR/.git" ]; then
  git -C "$BUILD_DIR" fetch --all --tags >> "$BUILD_LOG" 2>&1
  git -C "$BUILD_DIR" checkout "$REPO_REF" >> "$BUILD_LOG" 2>&1
  git -C "$BUILD_DIR" submodule update --init --recursive >> "$BUILD_LOG" 2>&1
else
  rm -rf "$BUILD_DIR"
  git clone --recursive "$REPO_URL" "$BUILD_DIR" >> "$BUILD_LOG" 2>&1
  git -C "$BUILD_DIR" checkout "$REPO_REF" >> "$BUILD_LOG" 2>&1
  git -C "$BUILD_DIR" submodule update --init --recursive >> "$BUILD_LOG" 2>&1
fi

# ---------------------------------------------------------------------------
# 6. Detectar arquitectura(s) de GPU (para acelerar / afinar el build)
# ---------------------------------------------------------------------------
log "6/9 Detectando compute capability de la(s) GPU(s)"
# Recoge todas las compute capabilities distintas presentes en el sistema,
# no solo la de la primera GPU, y las junta en formato "75;86;89" para
# CMAKE_CUDA_ARCHITECTURES (soporta build multi-arquitectura).
mapfile -t CUDA_ARCHES < <(nvidia-smi --query-gpu=compute_cap --format=csv,noheader | tr -d '.' | sort -u)
[ "${#CUDA_ARCHES[@]}" -gt 0 ] || die "No se pudo determinar el compute capability de la GPU."
CUDA_ARCH_LIST="$(IFS=';'; echo "${CUDA_ARCHES[*]}")"
log "Compute capability(es) detectada(s): ${CUDA_ARCH_LIST}"
if [ "${#CUDA_ARCHES[@]}" -gt 1 ]; then
  log "Atención: se detectaron GPUs con distinta compute capability. Se compilará para todas: ${CUDA_ARCH_LIST}"
fi

# ---------------------------------------------------------------------------
# 7. Compilar con CUDA forzado (sin fallback silencioso a CPU)
# ---------------------------------------------------------------------------
log "7/9 Compilando llama-cpp-python con GGML_CUDA=on"
cd "$BUILD_DIR"

export FORCE_CMAKE=1
export CMAKE_ARGS="-DGGML_CUDA=on -DCMAKE_CUDA_ARCHITECTURES=${CUDA_ARCH_LIST} -DCUDAToolkit_ROOT=${CUDA_HOME}"
export CUDACXX="$(command -v nvcc)"

# Limpia wheels previas de llama_cpp_python para no confundirlas con la
# que se va a generar en este build (evita instalar una wheel vieja/CPU).
mkdir -p "$WHEEL_DIR"
rm -f "$WHEEL_DIR"/llama_cpp_python-*.whl

BUILD_START_EPOCH="$(date +%s)"
log "Compilando... esto puede tardar varios minutos (log completo en ${BUILD_LOG})"
if [ "$VERBOSE" -eq 1 ]; then
  "$VENV_PY" -m pip wheel . --no-deps --no-cache-dir -w "$WHEEL_DIR" -v 2>&1 | tee -a "$BUILD_LOG" \
    || die "La compilación falló. Errores típicos: CUDA_ARCH incorrecta, RAM insuficiente para paralelizar, o falta de compute capability soportada por tu versión de nvcc."
else
  "$VENV_PY" -m pip wheel . --no-deps --no-cache-dir -w "$WHEEL_DIR" -v >> "$BUILD_LOG" 2>&1 \
    || die "La compilación falló. Errores típicos: CUDA_ARCH incorrecta, RAM insuficiente para paralelizar, o falta de compute capability soportada por tu versión de nvcc."
fi

WHEEL_FILE="$(ls -t "$WHEEL_DIR"/llama_cpp_python-*.whl 2>/dev/null | head -1)"
[ -n "$WHEEL_FILE" ] || die "No se generó ningún archivo .whl."
# Verifica que la wheel encontrada se generó realmente en este build,
# no una preexistente con timestamp confuso.
WHEEL_MTIME="$(stat -c %Y "$WHEEL_FILE")"
[ "$WHEEL_MTIME" -ge "$BUILD_START_EPOCH" ] || die "La wheel encontrada ($WHEEL_FILE) es anterior al inicio de este build. Algo no generó la wheel esperada."
log "Rueda generada: $WHEEL_FILE"

# ---------------------------------------------------------------------------
# 8. Instalar y verificar que CUDA quedó REALMENTE enlazado
# ---------------------------------------------------------------------------
log "8/9 Instalando la rueda y verificando soporte CUDA real"
"$VENV_PY" -m pip install --force-reinstall "$WHEEL_FILE" \
  >> "$BUILD_LOG" 2>&1 \
  || die "Fallo instalando la rueda recién compilada."

SITE_PKG_LIB_DIR="$("$VENV_PY" -c "import llama_cpp, os; print(os.path.join(os.path.dirname(llama_cpp.__file__), 'lib'))")"
# Búsqueda informativa: en builds recientes de ggml, el backend CUDA puede
# quedar enlazado estáticamente dentro de libggml.so en vez de generar un
# libggml-cuda.so separado, así que la ausencia de ese archivo concreto NO
# es por sí sola prueba de que falte soporte CUDA. La verificación real y
# determinante es la funcional, justo debajo.
if find "$SITE_PKG_LIB_DIR" -maxdepth 1 -iname "*cuda*" 2>/dev/null | grep -q .; then
  log "Librerías relacionadas con CUDA encontradas en ${SITE_PKG_LIB_DIR}: $(find "$SITE_PKG_LIB_DIR" -maxdepth 1 -iname '*cuda*' -printf '%f ' 2>/dev/null)"
else
  log "No se encontró ningún archivo .so con 'cuda' en el nombre bajo ${SITE_PKG_LIB_DIR}; puede ser normal si el backend CUDA quedó enlazado dentro de libggml.so. La comprobación funcional que sigue es la que decide."
fi

# Verificación funcional real y determinante: importa el paquete y
# pregunta directamente si el build soporta offload a GPU, tal como
# haría cualquier uso normal de la librería.
"$VENV_PY" - <<'PYEOF' || die "El build NO reporta soporte de GPU: llama_supports_gpu_offload() devolvió False. Revisa CMAKE_ARGS y el log de compilación (${BUILD_LOG})."
import sys
import llama_cpp

print(f"llama_cpp version: {llama_cpp.__version__}")
supports = llama_cpp.llama_supports_gpu_offload()
print(f"llama_supports_gpu_offload(): {supports}")
sys.exit(0 if supports else 1)
PYEOF

# ---------------------------------------------------------------------------
# 9. Resumen final
# ---------------------------------------------------------------------------
log "9/9 Instalación completada con soporte CUDA verificado (llama_supports_gpu_offload)"
echo "wheel: $WHEEL_FILE"
echo "cuda_arch(es): $CUDA_ARCH_LIST"
echo "lib_dir: $SITE_PKG_LIB_DIR"
echo "python usado: $VENV_PY"
if [ "$CREATE_VENV" -eq 1 ]; then
  echo "venv: $VENV_DIR (actívalo con 'source $VENV_DIR/bin/activate')"
elif [ "$VENV_PY" = "/venv/main/bin/python" ]; then
  echo "Se instaló en el entorno por defecto de vast.ai (/venv/main), ya activo por SSH."
fi

# ---------------------------------------------------------------------------
# 10. Verificación final visible (siempre en pantalla, no va a BUILD_LOG)
# ---------------------------------------------------------------------------
log "10/10 Verificación final"
 
echo "---- Import y soporte de GPU ----"
"$VENV_PY" -c "import llama_cpp; print(llama_cpp.__file__); print(llama_cpp.llama_supports_gpu_offload())"
 
echo
echo "---- Firma de Llava15ChatHandler.__init__ (características soportadas) ----"
"$VENV_PY" -c "from llama_cpp.llama_chat_format import Llava15ChatHandler; import inspect; print(inspect.signature(Llava15ChatHandler.__init__))"
