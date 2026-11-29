# Etapa200 — almacén persistente del componente macOS

Fecha:2026-11-29. Resultado: almacenamiento de sesiones implementado en Swift,
probado con archivos temporales y compilado dentro de Archer Control para ARM/Intel.
No está conectado a DriverKit; no habilita el arranque físico.

`BootSessionStore` mantiene un bloqueo flock no bloqueante durante su vida y serializa
sus métodos con NSLock. Usa un directorio previamente creado con permisos0700 del
usuario actual. Sus archivos tienen permisos0600, un único enlace y tipo regular;
se rechazan symlinks, hardlinks y FIFO. Las operaciones son relativas al descriptor
del directorio, con O_NOFOLLOW; se comprueba que el directorio, lock y registro no
hayan sido sustituidos. No se adopta una sustitución del archivo bajo el bloqueo.

prepare devuelve un lease solo después de persistir DIRTY: escritura completa en
un archivo nuevo, F_FULLFSYNC, rename atómico, fsync del directorio y otro F_FULLFSYNC
tras instalar el registro. La generación es monótona y no puede desbordarse. La
vinculación contiene ID de enumeración USB, época de transporte e instancia del
servicio. Esos campos deberán proceder del canal autenticado: el ID no demuestra
por sí mismo ni una frontera fría ni la propiedad real de la interfaz.

commit exige el lease activo exacto y un reporte de await_commit, frontera fría,
212 paquetes,174 escrituras BB, controles de firmware/BB correctos, ventanas
restauradas, drenaje válido y cero peticiones/cancelaciones/controles/H2C pendientes.
La edad del silencio se valida en el punto de aceptación del drenaje, antes del
cierre WLAN. Un reporte inválido de la sesión activa deja la instancia bloqueada.
Solo después de persistir CLEAN se devuelve el recibo con2 reservas y254 disponibles.

Cada reemplazo conserva los bytes anteriores en un archivo nuevo, y el registro
incluye el SHA256 del anterior. El sobre JSON verifica SHA256 del payload para
detectar corrupción; no es una firma ni autenticación frente al propietario del
sistema de archivos. No se importó, borró ni reinició el ledger de investigación.
El formato v1 se limita al boot; todavía no gestiona reservas de un supplicant vivo.

Tras cualquier fallo de escritura/sincronización la instancia queda bloqueada.
Un reinicio no restaura un lease ni permite repetir commit. DIRTY bloquea toda
readmisión; incluso CLEAN no puede readmitir la misma enumeración USB o instancia
de servicio. Una nueva enumeración no desbloquea un registro DIRTY: falta implementar
la recuperación fría explícita y verificada. No existe reparación automática,
borrado de pendientes ni recuperación de capacidades desde disco.

Pruebas:105 comprobaciones del almacén,18 puntos de interrupción por excepción
(7 de preparación y11 de commit), dos procesos terminados con _exit sin destructores,
reapertura tras fallo, rechazo de replay, lease ajeno, evidencia inválida, bloqueo
exclusivo, corrupción, symlinks, hardlinks, FIFO, sustitución del lock y permisos.
Se ejecutaron F_FULLFSYNC/fsync reales sobre archivos temporales. No se simuló un
corte eléctrico ni se probó otro sistema de archivos. Pasaron además31 pruebas de
parser/exportación/workflow de la app. La app universal usa firma local ad hoc;
no equivale a firma o provisioning DriverKit.

El primer empaquetado se detuvo en iconutil dentro del sandbox, después de compilar
ambas arquitecturas. El empaquetado fuera de ese límite completó icono y firma local.
No se cambiaron el generador ni el diseño del icono.

Pendiente: canal autenticado host↔servicio, ligadura de sus recibos a la capacidad
viva del controlador y recuperación fría tras una sesión DIRTY. No se añadió
BeginBoot ni se llama al almacén al iniciar la app. También quedan supplicant,
colas Ethernet, firma/activación DriverKit y contraste físico. No se instalaron
extensiones ni se hicieron transferencias USB/envíos de red. Progreso:66/100.
