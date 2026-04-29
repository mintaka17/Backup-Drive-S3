# =============================================================================
# orchestrator.sh
# Wrapper que ejecuta el script de backup y apaga la maquina si fue exitoso.
# Es este script el que se configura en el cron, no el de backup directamente.
# =============================================================================

cd /home/test/

GDRIVE_REMOTE=${GDriveRemoteName}
GDRIVE_FOLDER=${GDriveSourceFolder}
S3_REMOTE=${S3RemoteName}
S3_BUCKET=${BackupBucket}

BACKUP_SCRIPT="/home/test/gdrive_to_s3_backup.sh"

LOG_FILE="logs.log"
echo "" >> $LOG_FILE
echo "">> $LOG_FILE
echo "inicio respaldo $(date +%Y%m%d_%H%M%S)">> $LOG_FILE
echo "">> $LOG_FILE
echo "">> $LOG_FILE

log()   { echo "[$(date '+%H:%M:%S')] OK   $*" | tee -a "$LOG_FILE"; }
error() { echo "[$(date '+%H:%M:%S')] ERR  $*" | tee -a "$LOG_FILE"; }
info()  { echo "[$(date '+%H:%M:%S')] -->  $*" | tee -a "$LOG_FILE"; }


# -----------------------------------------------------------------------------
# Ejecutar el backup
# -----------------------------------------------------------------------------
info "Iniciando script de backup: $BACKUP_SCRIPT"

bash "$BACKUP_SCRIPT" "$GDRIVE_REMOTE" "$GDRIVE_FOLDER" "$S3_REMOTE" "$S3_BUCKET"   >> "$LOG_FILE"

exit_code_backup=$?

if [ $exit_code_backup -eq 0 ]; then
    echo "El script terminó correctamente (código: $exit_code_backup)"
else
    echo "El script falló con código: $exit_code_backup"
fi

echo "" >> $LOG_FILE
echo "">> $LOG_FILE
echo "fin de la invocación"
echo "apagando maquina"
echo "">> $LOG_FILE
echo "">> $LOG_FILE
sudo shutdown -h now