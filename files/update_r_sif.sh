#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# update_r_sif.sh
#
# Actualiza imágenes R de Apptainer.
#
# Soporta:
#   --apt   Paquetes Debian
#   --r     Paquetes CRAN
#   --bioc  Paquetes Bioconductor
#
# En Slurm usa automáticamente:
#
#   /tmp/$USER/$SLURM_JOB_ID (directorio único por ejecución)
#
# para evitar trabajar sobre almacenamiento compartido.
# ============================================================


# ============================================================
# Configuración
# ============================================================

R_REPO="https://cloud.r-project.org"

# Si estamos dentro de Slurm, toma automáticamente
# SLURM_CPUS_PER_TASK. Fuera de Slurm utiliza 4.
# R_NCPUS explícito tiene prioridad (p. ej. R_NCPUS=1).
R_NCPUS="${R_NCPUS:-${SLURM_CPUS_PER_TASK:-4}}"
R_SITE_LIB="/usr/local/lib/R/site-library"

if [[ ! "$R_NCPUS" =~ ^[1-9][0-9]*$ ]]; then
    echo "ERROR: R_NCPUS debe ser un entero positivo." >&2
    exit 1
fi

IMAGE=""

APT_PACKAGES=()
R_PACKAGES=()
BIOC_PACKAGES=()


# ============================================================
# Ayuda
# ============================================================

usage() {

cat <<'EOF'

Actualizador de imágenes R / Apptainer
=======================================

Uso:

  update_r_sif.sh -i IMAGEN [opciones]


OPCIONES

  -i, --image FILE

      Imagen SIF que se desea actualizar.

      La extensión .sif es opcional.


  --apt PKG...

      Instala uno o varios paquetes Debian
      utilizando apt-get.


  --r PKG...

      Instala uno o varios paquetes R desde CRAN.


  --bioc PKG...

      Instala uno o varios paquetes Bioconductor.


  -h, --help

      Muestra esta ayuda.


EJEMPLOS


1. Instalar un paquete CRAN:

  ./update_r_sif.sh \
      -i r-base_4.6.1.sif \
      --r ape


2. Instalar varios paquetes CRAN:

  ./update_r_sif.sh \
      -i r-base_4.6.1.sif \
      --r ape phytools terra


3. Instalar dependencias Debian:

  ./update_r_sif.sh \
      -i r-base_4.6.1.sif \
      --apt \
          libxml2-dev \
          libcurl4-openssl-dev \
          libssl-dev


4. Debian + CRAN:

  ./update_r_sif.sh \
      -i r-base_4.6.1.sif \
      --apt \
          libgdal-dev \
          libgeos-dev \
          libproj-dev \
          libsqlite3-dev \
      --r terra


5. Bioconductor:

  ./update_r_sif.sh \
      -i r-base_4.6.1.sif \
      --bioc \
          DESeq2 \
          edgeR \
          Biostrings


6. Tidyverse con dependencias del sistema:

  ./update_r_sif.sh \
      -i r-base_4.6.1.sif \
      --apt \
          libcurl4-openssl-dev \
          libuv1-dev \
          libxml2-dev \
          libssl-dev \
          libfontconfig1-dev \
          libfreetype-dev \
          libharfbuzz-dev \
          libfribidi-dev \
          libpng-dev \
          libtiff-dev \
          libjpeg-dev \
      --r tidyverse


FUNCIONAMIENTO

  1. Verifica Apptainer y fakeroot.

  2. Si se ejecuta mediante Slurm utiliza:

       /tmp/$USER/$SLURM_JOB_ID (directorio único por ejecución)

     como almacenamiento temporal local.

  3. Convierte el SIF a sandbox.

  4. Instala paquetes Debian, CRAN y/o Bioconductor.

  5. Verifica los paquetes solicitados.

  6. Construye un nuevo SIF.

  7. Conserva un respaldo de la imagen anterior.

  8. Sustituye la imagen original únicamente si todo terminó
     correctamente.


EOF
}


# ============================================================
# Sin argumentos -> ayuda
# ============================================================

if [[ $# -eq 0 ]]; then
    usage
    exit 0
fi


# ============================================================
# Leer argumentos
# ============================================================

MODE=""

while [[ $# -gt 0 ]]; do

    case "$1" in

        -i|--image)

            if [[ $# -lt 2 ]]; then
                echo "ERROR: falta el nombre de la imagen."
                exit 1
            fi

            IMAGE="$2"
            MODE=""
            shift 2
            ;;


        --apt)

            MODE="apt"
            shift
            ;;


        --r)

            MODE="r"
            shift
            ;;


        --bioc)

            MODE="bioc"
            shift
            ;;


        -h|--help)

            usage
            exit 0
            ;;


        -*)

            echo
            echo "ERROR: opción desconocida:"
            echo
            echo "  $1"
            echo
            usage
            exit 1
            ;;


        *)

            case "$MODE" in

                apt)
                    APT_PACKAGES+=("$1")
                    ;;

                r)
                    R_PACKAGES+=("$1")
                    ;;

                bioc)
                    BIOC_PACKAGES+=("$1")
                    ;;

                *)
                    echo
                    echo "ERROR: argumento inesperado:"
                    echo
                    echo "  $1"
                    echo
                    usage
                    exit 1
                    ;;

            esac

            shift
            ;;

    esac

done


# ============================================================
# Comprobar Apptainer
# ============================================================

if ! command -v apptainer >/dev/null 2>&1; then

    echo
    echo "ERROR: no se encontró Apptainer."
    echo

    exit 1

fi


# ============================================================
# Comprobar imagen
# ============================================================

if [[ -z "$IMAGE" ]]; then

    echo
    echo "ERROR: debes indicar una imagen con:"
    echo
    echo "  -i imagen.sif"
    echo

    exit 1

fi


if [[ "$IMAGE" != *.sif ]]; then
    IMAGE="${IMAGE}.sif"
fi


# Convertir a ruta absoluta.
#
# Esto es importante porque posteriormente trabajaremos
# dentro de /tmp.
IMAGE="$(readlink -f "$IMAGE")"


if [[ ! -f "$IMAGE" ]]; then

    echo
    echo "ERROR: no existe la imagen:"
    echo
    echo "  $IMAGE"
    echo

    exit 1

fi


# ============================================================
# Comprobar paquetes
# ============================================================

if [[ ${#APT_PACKAGES[@]} -eq 0 \
   && ${#R_PACKAGES[@]} -eq 0 \
   && ${#BIOC_PACKAGES[@]} -eq 0 ]]; then

    echo
    echo "ERROR: no especificaste ningún paquete."
    echo

    usage
    exit 1

fi


# ============================================================
# Rutas de la imagen
# ============================================================

IMAGE_DIR="$(dirname "$IMAGE")"
IMAGE_FILE="$(basename "$IMAGE")"

BASENAME="${IMAGE_FILE%.sif}"

TIMESTAMP="$(date +"%Y%m%d_%H%M%S")"


# ============================================================
# Directorio temporal
# ============================================================

# Un directorio único por ejecución evita colisiones dentro del mismo job.
if [[ -n "${SLURM_JOB_ID:-}" ]]; then
    WORKROOT="/tmp/${USER}/${SLURM_JOB_ID}"
else
    WORKROOT="/tmp/${USER}"
fi
mkdir -p "$WORKROOT"
WORKDIR="$(mktemp -d "${WORKROOT}/apptainer-${BASENAME}-XXXXXX")"
SANDBOX="${WORKDIR}/${BASENAME}-sandbox"
NEW_IMAGE="${WORKDIR}/${BASENAME}-new.sif"
BACKUP="${IMAGE_DIR}/${BASENAME}_${TIMESTAMP}_$$.sif"
DEST_TMP=""
REPLACED=0
RUNTIME_DIR="${WORKDIR}/runtime"
mkdir -p "$RUNTIME_DIR"


# ============================================================
# Temporales de Apptainer y R
# ============================================================

export APPTAINER_TMPDIR="$WORKDIR"
export TMPDIR="$WORKDIR"


# ============================================================
# Función de limpieza
# ============================================================

cleanup() {

    EXIT_CODE=$?

    echo

    if [[ -d "$WORKDIR" ]]; then

        echo "Limpiando:"
        echo
        echo "  $WORKDIR"
        echo

        rm -rf "$WORKDIR" 2>/dev/null || true

    fi

    if [[ -n "$DEST_TMP" && -f "$DEST_TMP" ]]; then
        rm -f -- "$DEST_TMP" || true
    fi

    if [[ $EXIT_CODE -ne 0 ]]; then

        echo
        echo "============================================================"
        echo " ERROR: actualización abortada"
        echo "============================================================"
        echo
        if [[ $REPLACED -eq 0 ]]; then
            echo "La imagen original NO fue reemplazada:"
        else
            echo "La imagen fue reemplazada; respaldo disponible: $BACKUP"
        fi
        echo
        echo "  $IMAGE"
        echo

    fi

}

trap cleanup EXIT


# ============================================================
# Ejecución aislada: no utilizar HOME ni bibliotecas R del host.
# ============================================================

container_exec() (
    cd /
    unset APPTAINER_BIND APPTAINER_BINDPATH SINGULARITY_BIND SINGULARITY_BINDPATH
    unset APPTAINER_MOUNT SINGULARITY_MOUNT
    apptainer exec --cleanenv --contain --no-mount hostfs,bind-paths \
        --workdir "$RUNTIME_DIR" --pwd / "$@"
)

sandbox_exec() {
    container_exec --fakeroot --writable "$SANDBOX" "$@"
}

r_exec() {
    # Los argumentos previos al nombre de imagen son opciones de Apptainer.
    local target="$1"; shift
    local flags=()
    if [[ "$target" == "$SANDBOX" && "${1:-}" == "--install" ]]; then
        flags=(--fakeroot --writable)
        shift
    fi
    container_exec "${flags[@]}" "$target" env \
        R_LIBS="" R_LIBS_USER=NULL \
        R_LIBS_SITE="$R_SITE_LIB:/usr/lib/R/site-library" \
        TMPDIR=/tmp TMP=/tmp TEMP=/tmp \
        Rscript --vanilla "$@"
}

R_SETUP='
    lib <- "/usr/local/lib/R/site-library"
    .libPaths(c(lib, "/usr/lib/R/site-library", .Library), include.site = FALSE)
    check_pkg <- function(pkg) {
        loadNamespace(pkg)
        path <- normalizePath(getNamespaceInfo(asNamespace(pkg), "path"), mustWork = TRUE)
        allowed <- normalizePath(.libPaths(), mustWork = TRUE)
        if (!dirname(path) %in% allowed) stop("Biblioteca inesperada: ", path)
        cat(pkg, as.character(packageVersion(pkg)), "->", path, "\n")
    }
    install_checked <- function(expr) {
        failed <- character()
        withCallingHandlers(expr, warning = function(w) {
            msg <- conditionMessage(w)
            if (grepl("non-zero exit status|installation of .* failed|not available", msg, ignore.case = TRUE)) {
                failed <<- c(failed, msg)
            }
        })
        if (length(failed)) stop(paste(failed, collapse = "\n"))
    }
'

verify_image() {
    local target="$1"
    r_exec "$target" -e "$R_SETUP"'
        cat(R.version.string, "\n")
        print(.libPaths())
        for (pkg in commandArgs(trailingOnly = TRUE)) check_pkg(pkg)
    ' "${R_PACKAGES[@]}" "${BIOC_PACKAGES[@]}"
    local pkg
    for pkg in "${APT_PACKAGES[@]}"; do
        container_exec "$target" dpkg-query -W -f='${Status}\n' "$pkg" | grep -Fx 'install ok installed'
    done
}


# ============================================================
# Información del entorno
# ============================================================

echo
echo "============================================================"
echo " Actualizador R / Apptainer"
echo "============================================================"
echo

echo "Host:"
echo
hostname
echo


if [[ -n "${SLURM_JOB_ID:-}" ]]; then

    echo "Slurm job:"
    echo
    echo "  $SLURM_JOB_ID"
    echo

fi


echo "Imagen:"
echo
echo "  $IMAGE"
echo

echo "Directorio temporal:"
echo
echo "  $WORKDIR"
echo

echo "CPUs para compilación R:"
echo
echo "  $R_NCPUS"
echo


echo "Espacio disponible en temporales:"
echo

df -h "$WORKDIR"

echo


# ============================================================
# Mostrar paquetes solicitados
# ============================================================

if [[ ${#APT_PACKAGES[@]} -gt 0 ]]; then

    echo "Paquetes Debian:"
    printf '  - %s\n' "${APT_PACKAGES[@]}"
    echo

fi


if [[ ${#R_PACKAGES[@]} -gt 0 ]]; then

    echo "Paquetes CRAN:"
    printf '  - %s\n' "${R_PACKAGES[@]}"
    echo

fi


if [[ ${#BIOC_PACKAGES[@]} -gt 0 ]]; then

    echo "Paquetes Bioconductor:"
    printf '  - %s\n' "${BIOC_PACKAGES[@]}"
    echo

fi


# ============================================================
# Comprobar fakeroot
# ============================================================

echo "============================================================"
echo "1. Comprobando fakeroot"
echo "============================================================"
echo


container_exec --fakeroot "$IMAGE" id


echo
echo "Fakeroot: OK"
echo


# ============================================================
# Crear sandbox
# ============================================================

echo "============================================================"
echo "2. Creando sandbox"
echo "============================================================"
echo

echo "Origen:"
echo
echo "  $IMAGE"
echo

echo "Destino:"
echo
echo "  $SANDBOX"
echo


time apptainer build \
    --fakeroot \
    --sandbox \
    "$SANDBOX" \
    "$IMAGE"


# ============================================================
# Paquetes Debian
# ============================================================

if [[ ${#APT_PACKAGES[@]} -gt 0 ]]; then

    echo
    echo "============================================================"
    echo "3. Instalando paquetes Debian"
    echo "============================================================"
    echo


    sandbox_exec \
        env DEBIAN_FRONTEND=noninteractive \
        apt-get update


    echo


    sandbox_exec \
        env DEBIAN_FRONTEND=noninteractive \
        apt-get install \
        -y \
        --no-install-recommends \
        "${APT_PACKAGES[@]}"


    echo
    echo "Limpiando APT..."
    echo


    sandbox_exec \
        apt-get clean


    sandbox_exec \
        bash -c 'rm -rf /var/lib/apt/lists/*'

fi


# ============================================================
# Preparar biblioteca R dentro del sandbox
# ============================================================

if [[ ${#R_PACKAGES[@]} -gt 0 || ${#BIOC_PACKAGES[@]} -gt 0 ]]; then
    echo "Preparando biblioteca interna: $R_SITE_LIB"
    # Sólo se limpian locks heredados dentro de esta copia temporal aislada.
    sandbox_exec bash -c '
        set -e
        lib="$1"
        mkdir -p "$lib"
        if [[ "$(readlink -f "$lib")" != "$lib" ]]; then
            echo "ERROR: ruta de biblioteca inesperada: $lib" >&2
            exit 1
        fi
        test -w "$lib"
        find "$lib" -mindepth 1 -maxdepth 1 -type d -name "00LOCK*" -print -exec rm -rf -- {} +
    ' bash "$R_SITE_LIB"
fi

# ============================================================
# Paquetes CRAN
# ============================================================

if [[ ${#R_PACKAGES[@]} -gt 0 ]]; then
    echo "============================================================"
    echo "4. Instalando paquetes CRAN"
    echo "============================================================"
    for PACKAGE in "${R_PACKAGES[@]}"; do
        [[ "$PACKAGE" =~ ^[A-Za-z][A-Za-z0-9.]*$ ]] || { echo "ERROR: paquete R no válido: $PACKAGE" >&2; exit 1; }
        echo "CRAN :: $PACKAGE"
        r_exec "$SANDBOX" --install -e "$R_SETUP"'
            args <- commandArgs(trailingOnly = TRUE)
            pkg <- args[1]; repo <- args[2]; n <- as.integer(args[3])
            options(repos = c(CRAN = repo), Ncpus = n)
            cat("Biblioteca de instalación:", lib, "\n")
            print(.libPaths())
            install_checked(install.packages(pkg, lib = lib, Ncpus = n))
            check_pkg(pkg)
            if (!dir.exists(file.path(lib, pkg))) stop("Paquete no instalado en la biblioteca destino: ", pkg)
        ' "$PACKAGE" "$R_REPO" "$R_NCPUS"
    done
fi

# ============================================================
# Bioconductor
# ============================================================

if [[ ${#BIOC_PACKAGES[@]} -gt 0 ]]; then
    echo "============================================================"
    echo "5. Instalando paquetes Bioconductor"
    echo "============================================================"
    echo "Comprobando BiocManager..."
    r_exec "$SANDBOX" --install -e "$R_SETUP"'
        args <- commandArgs(trailingOnly = TRUE)
        n <- as.integer(args[2])
        options(repos = c(CRAN = args[1]), Ncpus = n)
        if (!requireNamespace("BiocManager", quietly = TRUE)) {
            install_checked(install.packages("BiocManager", lib = lib, Ncpus = n))
        }
        check_pkg("BiocManager")
    ' "$R_REPO" "$R_NCPUS"
    for PACKAGE in "${BIOC_PACKAGES[@]}"; do
        [[ "$PACKAGE" =~ ^[A-Za-z][A-Za-z0-9.]*$ ]] || { echo "ERROR: paquete Bioconductor no válido: $PACKAGE" >&2; exit 1; }
        echo "Bioconductor :: $PACKAGE"
        r_exec "$SANDBOX" --install -e "$R_SETUP"'
            args <- commandArgs(trailingOnly = TRUE)
            pkg <- args[1]; n <- as.integer(args[3])
            options(repos = c(CRAN = args[2]), Ncpus = n)
            install_checked(BiocManager::install(pkg, lib = lib, ask = FALSE, update = FALSE, Ncpus = n))
            check_pkg(pkg)
        ' "$PACKAGE" "$R_REPO" "$R_NCPUS"
    done
fi

# ============================================================
# Verificar R y paquetes en sandbox sin fakeroot
# ============================================================

echo "============================================================"
echo "6. Verificando sandbox"
echo "============================================================"
verify_image "$SANDBOX"


# ============================================================
# Construir nuevo SIF
# ============================================================

echo
echo "============================================================"
echo "7. Construyendo nuevo SIF"
echo "============================================================"
echo

echo "Sandbox:"
echo
echo "  $SANDBOX"
echo

echo "Nuevo SIF temporal:"
echo
echo "  $NEW_IMAGE"
echo


time apptainer build \
    --fakeroot \
    "$NEW_IMAGE" \
    "$SANDBOX"


# ============================================================
# Verificar nuevo SIF
# ============================================================

echo
echo "============================================================"
echo "8. Verificando nuevo SIF"
echo "============================================================"
echo


verify_image "$NEW_IMAGE"


# ============================================================
# Backup
# ============================================================

echo
echo "============================================================"
echo "9. Guardando respaldo"
echo "============================================================"
echo


echo "Imagen anterior:"
echo
echo "  $IMAGE"
echo

echo "Backup:"
echo
echo "  $BACKUP"
echo


cp -p "$IMAGE" "$BACKUP"


# ============================================================
# Reemplazar imagen original
# ============================================================

echo
echo "============================================================"
echo "10. Instalando nueva imagen"
echo "============================================================"
echo


# Copiar primero con nombre temporal en el filesystem destino.
#
# Esto evita dejar una imagen incompleta si una copia falla.
DEST_TMP="$(mktemp "${IMAGE_DIR}/.${BASENAME}.new-XXXXXX.sif")"
cp "$NEW_IMAGE" "$DEST_TMP"
chmod --reference="$IMAGE" "$DEST_TMP"

# Verificar la copia final antes del reemplazo.
verify_image "$DEST_TMP"

# mv dentro del mismo filesystem es atómico.
mv -f -- "$DEST_TMP" "$IMAGE"
REPLACED=1
DEST_TMP=""


# ============================================================
# Resultado
# ============================================================

echo
echo "============================================================"
echo " ACTUALIZACIÓN COMPLETADA"
echo "============================================================"
echo

echo "Imagen actual:"
echo
echo "  $IMAGE"
echo

echo "Backup:"
echo
echo "  $BACKUP"
echo

echo "La imagen fue actualizada correctamente."
echo


# ============================================================
# Final correcto
# ============================================================

exit 0