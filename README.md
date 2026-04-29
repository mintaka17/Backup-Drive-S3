# Backup-Drive-S3
Respaldo de Drive a S3 usando rclone
Sistema de respaldo automatizado de **Google Drive → Amazon S3** usando [rclone](https://rclone.org/), desplegado sobre una instancia EC2 administrada completamente con CloudFormation.

La instancia se enciende de forma programada, ejecuta el respaldo, y se apaga sola. Un segundo scheduler actúa como seguro en caso de fallo.

---

## Arquitectura

<img width="686" height="622" alt="diagrama-backup" src="https://github.com/user-attachments/assets/011f0a59-26be-4668-8657-2d35e6985d12" />

```
EventBridge Scheduler (Start)
        │ StartInstances
        ▼
   EC2 Instance  ──── IAM Role (s3:PutObject + SSM) ────▶ Amazon S3
        │                                                  (destino ZIP)
      cron
        │ dispara
        ▼
  orchestrator.sh  (script principal)
        │
        ▼
  gdrive_to_s3_backup.sh  (rclone)
        │  OAuth2 / API
        ▼
   Google Drive (origen)
        │
  shutdown al finalizar
        │
        ▼
EventBridge Scheduler (Stop)  ← seguro si el script falla
```

**Flujo completo:**

1. EventBridge Scheduler arranca la EC2 en el horario configurado.
2. El cron interno dispara `orchestrator.sh`.
3. El orquestador llama a `gdrive_to_s3_backup.sh`, que con rclone:
   - Descarga los archivos de la carpeta de Google Drive especificada.
   - Exporta tipos nativos de Google (Docs → `.docx`, Sheets → `.xlsx`, Slides → `.pptx`, Drawings → `.png`).
   - Comprime todo en un único `.zip` con timestamp.
   - Sube el ZIP a S3 bajo la ruta `<prefijo>/<YYYY/MM/DD>/gdrive_backup_<timestamp>.zip`.
4. Al terminar (exitoso o no), la instancia ejecuta `shutdown -h now`.
5. Un segundo EventBridge actúa como apagado de seguridad por si el script falló antes del shutdown.

---

## Estructura del proyecto

```
.
├── stack-final.yaml            # Plantilla CloudFormation (toda la infra)
├── orchestrator.sh             # Wrapper cron → backup → shutdown
├── gdrive_to_s3_backup.sh      # Script de respaldo (rclone)
└── rclone-ejemplo.rtf          # Ejemplo de rclone.conf con los remotes necesarios
```

> Los scripts `orchestrator.sh` y `gdrive_to_s3_backup.sh` se inyectan automáticamente en la EC2 como parte del **UserData** del stack. No es necesario copiarlos manualmente a la instancia.

---

## Resumen del proceso de configuración

Antes de tener el sistema funcionando hay que completar cuatro fases en orden:

```
Fase 1: Google Cloud   →   Fase 2: rclone en local   →   Fase 3: Stack en AWS   →   Fase 4: Copiar rclone.conf a la EC2
```

---

## Fase 1 — Configuración en Google Cloud Console

La autenticación con Google Drive usa OAuth2. Para eso se necesita un proyecto en Google Cloud con la API de Drive habilitada y unas credenciales OAuth propias. Esto se hace una única vez.

### 1.1 Crear el proyecto

1. Ir a [https://console.cloud.google.com](https://console.cloud.google.com) e iniciar sesión con la cuenta Google de la organización.
2. En la barra superior hacer clic en el selector de proyectos → **Proyecto nuevo**.
3. Asignar un nombre (ej. `gdrive-backup`) y hacer clic en **Crear**.
4. Asegurarse de que el proyecto recién creado quede seleccionado en el selector antes de continuar.

### 1.2 Habilitar la Google Drive API

1. En el menú lateral izquierdo ir a **APIs y servicios → Biblioteca**.
2. En el buscador escribir `Google Drive API`.
3. Seleccionar el resultado **Google Drive API** y hacer clic en **Habilitar**.
4. Esperar a que la habilitación se complete (redirige automáticamente a la página de la API).

### 1.3 Configurar la pantalla de consentimiento OAuth

Este paso es obligatorio antes de poder crear credenciales OAuth2.

1. En el menú lateral ir a **APIs y servicios → Pantalla de consentimiento de OAuth**.
2. En **Tipo de usuario** seleccionar **Interno** (restringe el acceso solo a usuarios de la organización Google Workspace).
3. Hacer clic en **Crear**.
4. Completar los campos obligatorios:
   - **Nombre de la aplicación**: ej. `gdrive-backup-rclone`
   - **Correo electrónico de asistencia del usuario**: seleccionar tu cuenta
   - **Información de contacto del desarrollador**: ingresar tu email
5. Hacer clic en **Guardar y continuar**.
6. En la pantalla de **Permisos** no agregar ningún scope adicional → **Guardar y continuar**.
7. En el resumen final hacer clic en **Volver al panel**.

### 1.4 Crear las credenciales OAuth 2.0

1. En el menú lateral ir a **APIs y servicios → Credenciales**.
2. Hacer clic en **+ Crear credenciales → ID de cliente OAuth 2.0**.
3. En **Tipo de aplicación** seleccionar **Aplicación de escritorio**.
4. Asignar un nombre (ej. `rclone-local`) y hacer clic en **Crear**.
5. En la ventana de confirmación aparecerán el **ID de cliente** y el **Secreto de cliente**. Copiarlos y guardarlos; se usarán en la Fase 2.

> También se pueden descargar como JSON con el botón **Descargar JSON** para tenerlos a mano.

---

## Fase 2 — Configuración de rclone en local

La autenticación OAuth2 con Google Drive requiere un navegador, por lo que `rclone config` se ejecuta en el equipo local. El archivo `rclone.conf` resultante es el que luego se copia a la instancia EC2.

### 2.1 Instalar rclone

**macOS (Homebrew):**
```bash
brew install rclone
```

**Linux (script oficial):**
```bash
curl https://rclone.org/install.sh | sudo bash
```

**Windows:** Descargar el instalador desde [https://rclone.org/install/](https://rclone.org/install/).

Verificar la instalación:
```bash
rclone version
```

### 2.2 Configurar el remote de Google Drive

Ejecutar el asistente interactivo:

```bash
rclone config
```

Cuando aparezca el menú principal escribir `n` y presionar Enter para crear un nuevo remote. Luego completar cada pregunta como se indica:

| Pregunta | Respuesta |
|---|---|
| `name>` | `gdrive` (debe coincidir con el parámetro `GDriveRemoteName` del stack) |
| `Storage>` | escribir el número correspondiente a **Google Drive** |
| `client_id>` | pegar el **ID de cliente** obtenido en el paso 1.4 |
| `client_secret>` | pegar el **Secreto de cliente** obtenido en el paso 1.4 |
| `scope>` | `2` → `drive.readonly` (solo lectura) |
| `root_folder_id>` | dejar vacío, Enter |
| `service_account_file>` | dejar vacío, Enter |
| `Edit advanced config?` | `n` |
| `Use auto config?` | `y` → se abrirá el navegador para autenticar con Google |

Autenticar con la cuenta Google que tiene acceso al Drive a respaldar. Una vez autorizado, la terminal confirmará que el token fue guardado. Cuando pregunte si es un Shared Drive responder `n` salvo que corresponda.

Al final confirmar con `y` cuando pregunte si la configuración es correcta.

### 2.3 Configurar el remote de S3

Dentro del mismo `rclone config`, escribir `n` nuevamente para agregar un segundo remote:

| Pregunta | Respuesta |
|---|---|
| `name>` | `s3` (debe coincidir con el parámetro `S3RemoteName` del stack) |
| `Storage>` | número correspondiente a **Amazon S3 Compliant Storage Providers** |
| `provider>` | número correspondiente a **Amazon Web Services (AWS) S3** |
| `env_auth>` | `true` → usa el IAM Role de la instancia, sin Access Keys |
| `access_key_id>` | dejar vacío, Enter |
| `secret_access_key>` | dejar vacío, Enter |
| `region>` | región del bucket, ej. `us-east-1` |
| `endpoint>` | dejar vacío, Enter |
| `location_constraint>` | dejar vacío, Enter |
| `acl>` | dejar vacío, Enter |
| `server_side_encryption>` | `1` → `AES256` |
| `sse_kms_key_id>` | dejar vacío, Enter |
| `storage_class>` | `1` → `STANDARD` |
| `Edit advanced config?` | `n` |

Confirmar con `y` y luego salir del asistente con `q`.

### 2.4 Ubicación y contenido del archivo generado

rclone guarda la configuración en:

| Sistema | Ruta |
|---|---|
| macOS / Linux | `~/.config/rclone/rclone.conf` |
| Windows | `%APPDATA%\rclone\rclone.conf` |

El archivo tendrá una estructura similar a esta:

```ini
[gdrive]
type = drive
client_id = <tu_client_id>
client_secret = <tu_client_secret>
scope = drive.readonly
token = {"access_token":"...","token_type":"Bearer","refresh_token":"...","expiry":"..."}
team_drive =

[s3]
type = s3
provider = AWS
env_auth = true
region = us-east-1
server_side_encryption = AES256
storage_class = STANDARD
```

> El campo `token` dentro de `[gdrive]` es generado automáticamente por el flujo OAuth2 y contiene el refresh token. **No lo modifiques manualmente.**

Dejar este archivo abierto o a mano; se necesitará en la Fase 4.

---

## Fase 3 — Despliegue del stack en AWS

El stack crea toda la infraestructura necesaria: bucket S3, instancia EC2, roles IAM y los dos schedulers de EventBridge.

### 3.1 Parámetros del stack

| Parámetro | Descripción | Default |
|---|---|---|
| `ProjectName` | Prefijo para nombrar todos los recursos | `back` |
| `Environment` | Ambiente (`dev`, `staging`, `prod`) | `dev` |
| `GDriveRemoteName` | Nombre del remote de Google Drive en `rclone.conf` | `drive` |
| `GDriveSourceFolder` | Carpeta de Google Drive a respaldar | `ToResp` |
| `S3RemoteName` | Nombre del remote de S3 en `rclone.conf` | `s3` |
| `S3BackupPrefix` | Prefijo/carpeta dentro del bucket para los ZIPs | `pref` |
| `EventBridgeSchedule` | Cron de **encendido** de la EC2 (UTC) | `cron(0 13 ? * TUE *)` |
| `EventBridgeStopSchedule` | Cron de **apagado de seguridad** de la EC2 (UTC) | `cron(30 14 ? * TUE *)` |

> **Importante con los horarios:** `EventBridgeSchedule` (encendido) debe configurarse algunos minutos antes del cron interno de la instancia para que esté lista cuando el timer dispare. `EventBridgeStopSchedule` (apagado de seguridad) debe ser posterior al tiempo estimado de finalización del backup.

### 3.2 Crear el stack desde la consola AWS

1. Iniciar sesión en [https://console.aws.amazon.com](https://console.aws.amazon.com).
2. En el buscador de servicios escribir `CloudFormation` y seleccionarlo.
3. Hacer clic en **Crear stack → Con recursos nuevos (estándar)**.
4. En la sección **Especificar plantilla**:
   - Seleccionar **Cargar un archivo de plantilla**.
   - Hacer clic en **Elegir archivo** y seleccionar el archivo `stack-final.yaml` proporcionado.
   - Hacer clic en **Siguiente**.
5. En **Especificar detalles del stack**:
   - **Nombre del stack**: ej. `gdrive-s3-backup`
   - Completar los parámetros según la tabla del paso 3.1.
   - Hacer clic en **Siguiente**.
6. En **Configurar opciones del stack**: no es necesario modificar nada → **Siguiente**.
7. En la pantalla de **Revisión**:
   - Al final de la página marcar la casilla **Reconozco que AWS CloudFormation podría crear recursos de IAM con nombres personalizados**.
   - Hacer clic en **Enviar**.
8. CloudFormation mostrará el stack en estado `CREATE_IN_PROGRESS`. Esperar a que pase a `CREATE_COMPLETE` (tarda aproximadamente 2-3 minutos).

### 3.3 Recursos creados por el stack

- **S3 Bucket** — con versionado, cifrado AES256, bloqueo de acceso público y ciclo de vida (→ Glacier a los 90 días, versiones antiguas eliminadas a los 60 días).
- **EC2 Instance** (t3.micro) — con los scripts inyectados vía UserData y rclone + zip preinstalados.
- **IAM Role EC2** — permisos `s3:PutObject/GetObject/DeleteObject/ListBucket` sobre el bucket + `AmazonSSMManagedInstanceCore` para acceso vía SSM.
- **IAM Role Scheduler** — permisos `ec2:StartInstances` y `ec2:StopInstances` sobre la instancia.
- **EventBridge Scheduler Start** — arranca la EC2 según el schedule configurado.
- **EventBridge Scheduler Stop** — apaga la EC2 como seguro en caso de fallo del script.

---

## Fase 4 — Copiar rclone.conf a la instancia vía SSM

Con el stack desplegado, el último paso es transferir el `rclone.conf` generado en local a la instancia EC2. El acceso se hace por **SSM Session Manager**, sin necesidad de SSH ni llaves PEM.

### 4.1 Conectar a la instancia desde la consola AWS

1. En la consola AWS ir a **EC2 → Instancias**.
2. Localizar la instancia creada por el stack (su nombre sigue el patrón `<ProjectName>-<Environment>-server`).
3. Seleccionar la instancia y hacer clic en **Conectar**.
4. En la pestaña **Session Manager** hacer clic en **Conectar**.
5. Se abrirá una terminal en el navegador conectada a la instancia.

> Si el botón **Conectar** está deshabilitado, esperar un par de minutos a que el agente SSM termine de inicializarse tras el arranque de la instancia.

### 4.2 Revisar ruta para crear archivo configuración rclone

En la terminal SSM ejecutar:

```bash
rclone config file
```
generalmente entrega esta ruta de donde podría crearse
/root/.config/rclone/rclone.conf

### 4.3 Crear el archivo rclone.conf

```bash
nano /root/.config/rclone/rclone.conf
```
Pegar el contenido completo del `rclone.conf` generado en local (Fase 2). Debe incluir ambos bloques: `[gdrive]` y `[s3]`.

Para guardar y salir de nano: `Ctrl + O` → `Enter` → `Ctrl + X`.

### 4.4 Verificar la configuración

Confirmar que rclone reconoce ambos remotes:

```bash
rclone listremotes
```

La salida debe mostrar:

```
gdrive:
s3:
```

Opcionalmente, hacer una prueba de acceso al Drive:

```bash
rclone ls gdrive:<nombre_de_la_carpeta> --max-depth 1
```

Si lista archivos sin errores, la configuración es correcta y el sistema está listo. El backup se ejecutará automáticamente en el siguiente ciclo programado por EventBridge.

---

## Logs

Dentro de la instancia, en `/home/test/`:

| Archivo | Contenido |
|---|---|
| `logs.log` | Log del orquestador (inicio, fin, código de salida) |
| `logs_rclone.log` | Log detallado de rclone (descarga y subida) |
| `userData.log` | Log de inicialización del UserData |

---

## Exportación de tipos nativos de Google

| Tipo en Drive | Formato exportado |
|---|---|
| Google Docs | `.docx` |
| Google Sheets | `.xlsx` |
| Google Slides | `.pptx` |
| Google Drawings | `.png` |
| Archivos Office subidos por usuarios | sin cambios |
| Imágenes, PDFs, ZIPs, etc. | sin cambios |

---

## Estructura del ZIP en S3

```
s3://<bucket>/<S3BackupPrefix>/<YYYY>/<MM>/<DD>/gdrive_backup_<YYYYMMDD_HHMMSS>.zip
```

Ejemplo:

```
s3://back-prod-123456789012/backups/2025/04/29/gdrive_backup_20250429_130512.zip
```

---

## Notas de seguridad

- El remote S3 usa `env_auth = true`: las credenciales AWS las provee el IAM Role de la instancia. **No se almacenan Access Keys en el `rclone.conf`**.
- El scope de Google Drive es `drive.readonly`: rclone solo puede leer, nunca modificar el Drive.
- El bucket tiene **bloqueo total de acceso público** y **cifrado AES256** habilitados por defecto.
- El acceso a la instancia es exclusivamente vía **SSM Session Manager**. No hay puertos abiertos ni llaves PEM.
