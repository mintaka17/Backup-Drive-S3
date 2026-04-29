# =============================================================================
# gdrive_to_s3_backup.sh
# Respaldo de Google Drive -> Amazon S3 usando rclone

# parametros
#   1.- GDRIVE_REMOTE = nombre del remote de google en rclone
#   2.- GDRIVE_FOLDER = nombre de la carpeta de google a respaldar
#   3.- S3_REMOTE = nombre del remote de s3 en rclone
#   4.- S3_BUCKET = nombre del bucket destino donde se almacenara el respaldo
#
# Exportacion de tipos nativos de Google:
#   - Google Docs   -> .docx
#   - Google Sheets -> .xlsx
#   - Google Slides -> .pptx
#   - Google Drawing-> .png
#   - Archivos Office subidos por usuarios -> sin cambios
#   - El resto (imagenes, PDFs, zips...)   -> sin cambios
#
# El resultado en S3 es un unico archivo ZIP con fecha en el nombre.
# =============================================================================

echo "variables ingresadas: $1 $2 $3 $4"


# -----------------------------------------------------------------------------
# CONFIGURACION -- Ajusta estos valores antes de ejecutar
# -----------------------------------------------------------------------------
GDRIVE_REMOTE=$1                 # Nombre del remote de Google Drive en rclone
GDRIVE_FOLDER=$2   # Ruta dentro de Google Drive (vacio = raiz)
S3_REMOTE=$3                      # Nombre del remote S3 en rclone
S3_BUCKET=$4        # Nombre del bucket S3






S3_PATH=${S3BackupPrefix}              # Prefijo/carpeta dentro del bucket

LOCAL_TEMP_DIR="/tmp/gdrive_backup_$$"
LOG_FILE="logs_rclone.log"

EXIT_CODE_DOWNLOAD=0
EXIT_CODE_UPLOAD=0


# -----------------------------------------------------------------------------
# LOGGING
# -----------------------------------------------------------------------------
log()     { echo "[$(date '+%H:%M:%S')] OK   $*" | tee -a "$LOG_FILE"; }
warn()    { echo "[$(date '+%H:%M:%S')] WARN $*" | tee -a "$LOG_FILE"; }
error()   { echo "[$(date '+%H:%M:%S')] ERR  $*" | tee -a "$LOG_FILE"; }
info()    { echo "[$(date '+%H:%M:%S')] -->  $*" | tee -a "$LOG_FILE"; }
section() { echo -e "\n=== $* ===" | tee -a "$LOG_FILE"; }

# -----------------------------------------------------------------------------
# VARIABLES GLOBALES
# -----------------------------------------------------------------------------
ZIP_FILE=""
STAT_FILES=0
START_TIME=$(date +%s)

# -----------------------------------------------------------------------------
# PASO 0 -- Verificar dependencias
# -----------------------------------------------------------------------------
check_dependencies() {
    section "Verificando dependencias"
    # Verificar zip
    if command -v zip >/dev/null 2>&1; then
        log "zip encontrado: $(command -v zip)"
    else
        error "zip NO encontrado"
        echo "  Instálalo con:"
        echo "  sudo apt install zip   /   brew install zip"
        return 1
    fi

    # Verificar rclone; si no está, intentar instalarlo sin romper el flujo
    if command -v rclone >/dev/null 2>&1; then
        log "rclone encontrado: $(command -v rclone)"
    else
        error "rclone NO encontrado. Intentando instalar..."

        if command -v apt-get >/dev/null 2>&1; then
            sudo apt-get update >/dev/null 2>&1 || true
            sudo apt-get install -y rclone >/dev/null 2>&1 || true

        elif command -v dnf >/dev/null 2>&1; then
            sudo dnf install -y rclone >/dev/null 2>&1 || true

        elif command -v yum >/dev/null 2>&1; then
            sudo yum install -y rclone >/dev/null 2>&1 || true

        elif command -v brew >/dev/null 2>&1; then
            brew install rclone >/dev/null 2>&1 || true

        else
            error "No se encontró un gestor de paquetes compatible para instalar rclone automáticamente"
        fi

        # Verificar nuevamente después del intento
        if command -v rclone >/dev/null 2>&1; then
            log "rclone instalado correctamente: $(command -v rclone)"
        else
            error "No se pudo instalar rclone automáticamente"
            echo "  Instálalo manualmente desde: https://rclone.org/install/"
            return 1
        fi
    fi

    # Validar remotes
    if ! rclone listremotes 2>/dev/null | grep -q "^$GDRIVE_REMOTE:"; then
        error "Remote '$GDRIVE_REMOTE' no configurado. Ejecuta: rclone config"
        return 1
    fi

    if ! rclone listremotes 2>/dev/null | grep -q "^$S3_REMOTE:"; then
        error "Remote '$S3_REMOTE' no configurado. Ejecuta: rclone config"
        return 1
    fi

    log "Remotes OK: $GDRIVE_REMOTE: y $S3_REMOTE:"
    return 0
}

# -----------------------------------------------------------------------------
# PASO 1 -- Descargar Google Drive exportando nativos como Office
# -----------------------------------------------------------------------------
download_from_gdrive() {
    section "PASO 1/3 -- Descargando Google Drive"

    mkdir -p "$LOCAL_TEMP_DIR/files"

    rclone copy "$GDRIVE_REMOTE:$GDRIVE_FOLDER" "$LOCAL_TEMP_DIR/files" \
        --drive-export-formats "docx,xlsx,pptx,png,json" \
        --progress \
        --transfers 8 \
        --checkers 16 \
        --drive-acknowledge-abuse \
        --log-file  "$LOG_FILE" \
        --log-level INFO \
        --stats 15s
    EXIT_CODE_DOWNLOAD=$?   # <-- captura aquí

    if [ $EXIT_CODE_DOWNLOAD -eq 0 ]; then
        STAT_FILES=$(find "$LOCAL_TEMP_DIR/files" -type f | wc -l)
        log "Descarga completada -- $STAT_FILES archivos"
    else
        error "Error durante la descarga desde Google Drive"
        exit 1
    fi
}

# -----------------------------------------------------------------------------
# PASO 2 -- Comprimir todo en un ZIP
# -----------------------------------------------------------------------------
compress_to_zip() {
    section "PASO 2/3 -- Comprimiendo en ZIP"

    local zip_name="gdrive_backup_$(date +%Y%m%d_%H%M%S).zip"
    ZIP_FILE="$LOCAL_TEMP_DIR/$zip_name"

    info "Archivo ZIP: $ZIP_FILE"

    pushd "$LOCAL_TEMP_DIR/files" > /dev/null

    if zip -r "$ZIP_FILE" . >> "$LOG_FILE" 2>&1; then
        local zip_size
        zip_size=$(du -sh "$ZIP_FILE" | cut -f1)
        log "ZIP creado -- $zip_name ($zip_size)"
    else
        error "Error al crear el ZIP"
        popd > /dev/null
        exit 1
    fi


    popd > /dev/null
}

# -----------------------------------------------------------------------------
# PASO 3 -- Subir el ZIP a S3
# -----------------------------------------------------------------------------
upload_to_s3() {
    section "PASO 3/3 -- Subiendo ZIP a Amazon S3"

    local timestamp zip_name s3_dest
    timestamp=$(date +%Y/%m/%d)
    zip_name=$(basename "$ZIP_FILE")
    s3_dest="$S3_REMOTE:$S3_BUCKET/$S3_PATH/$timestamp/$zip_name"

    info "Destino: s3://$S3_BUCKET/$S3_PATH/$timestamp/$zip_name"

    rclone copyto "$ZIP_FILE" "$s3_dest" \
        --progress \
        --s3-chunk-size 64M \
        --s3-upload-concurrency 8 \
        --log-file  "$LOG_FILE" \
        --log-level INFO \
        --stats 15s
    EXIT_CODE_UPLOAD=$?   # <-- captura aquí


    if [ $EXIT_CODE_UPLOAD -eq 0 ]; then
        log "Subida completada: s3://$S3_BUCKET/$S3_PATH/$timestamp/$zip_name"
    else
        error "Error durante la subida a S3"
        exit 1
    fi
}

# -----------------------------------------------------------------------------
# REPORTE FINAL
# -----------------------------------------------------------------------------
print_summary() {
    local end_time elapsed
    end_time=$(date +%s)
    elapsed=$((end_time - START_TIME))

    section "RESUMEN"
    echo "  Archivos descargados : $STAT_FILES"
    local zip_file_display
    zip_file_display="$ZIP_FILE"
    if [ -z "$zip_file_display" ]; then
        zip_file_display="ninguno"
    fi
    echo "  ZIP subido           : $(basename "$zip_file_display")"
    echo "  Tiempo total         : $((elapsed / 60))m $((elapsed % 60))s"
    echo "  Log                  : $LOG_FILE"
}

# -----------------------------------------------------------------------------
# SENALES Y MAIN
# -----------------------------------------------------------------------------
trap 'error "Script interrumpido"; exit 130' INT TERM

main() {

    check_dependencies
    download_from_gdrive
    compress_to_zip
    upload_to_s3
    print_summary

    if [ $EXIT_CODE_DOWNLOAD -eq 0 ] && [ $EXIT_CODE_UPLOAD -eq 0 ]; then
        log "Backup finalizado correctamente (download=$EXIT_CODE_DOWNLOAD, upload=$EXIT_CODE_UPLOAD)"
        exit 0
    else
        error "Backup finalizado con errores (download=$EXIT_CODE_DOWNLOAD, upload=$EXIT_CODE_UPLOAD)"
        exit 1
    fi
}

main "$@"