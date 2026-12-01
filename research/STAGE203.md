# Etapa203 — propietario del lease y reporte de frontera del controlador

Fecha:2026-12-03. Resultado: propietario nativo, reporte C++/Swift y rutas de
prepare/query/commit/cancel implementados y compilados. Activación de arranque
desactivada explícitamente; extensión no instalada, sin llamadas reales al USB.

`DriverBootOwner` admite una sola reclamación por instancia y conserva binding,
nonce de conexión, UUID del lease, generación y digest DIRTY. Rechaza otra instancia,
conexión o época, generaciones que desborden, reclamaciones repetidas y mensajes
antiguos. El contador del UserClient es consecutivo para todas sus operaciones;
el propietario también exige un contador creciente entre sus comandos, permitiendo
consultas de metadatos intercaladas. Cerrar o perder autorización de la conexión
cancela su propietario y conserva el fallo. Otra conexión no puede cancelar el lease.

El coordinador conserva los controles efectivamente leídos/verificados, número de
paquetes/escrituras, perfil frío comprobado, restauración y recibo RX con edad del
silencio en su aceptación. Solo produce hechos de frontera en await_commit, sin
error, con firmware finalizado, todas las ventanas restauradas y ninguna acción
pendiente. Perfil frío significa los controles comprobados por las ventanas196;
no es una certificación criptográfica de retirada física del USB.

El nuevo reporte de192 bytes (tag6) vincula esos hechos al lease, nonce, generación,
digest DIRTY y contador de la consulta. Contiene212 paquetes,174 escrituras BB,
controles de firmware/BB,250ms mínimos de silencio, edad<=10ms al aceptar el drenaje,
descartes y cero pendientes/cancelaciones/H2C. Los hechos se obtienen del coordinador,
no de campos enviados por la app. El decoder de comandos136 rechaza un reporte192.
Ambos codecs rechazan bits reservados, campos o tamaños incompatibles.

Para commit se exige haber emitido ese reporte, conservar await_commit real,
recibir la misma conexión/lease y generación DIRTY+1, dos reservas/254 disponibles
y un digest CLEAN distinto del DIRTY. El coordinador vuelve a comprobar su frontera
antes de completar. El digest es una declaración de la app autorizada sobre su
persistencia; DriverKit no verifica archivos ni convierte SHA256 en una firma.
La implementación actual de bootstrap no somete H2C, y no se admiten otros emisores.

Las rutas internas ApplyIPCLease/CopyIPCLeaseBoundary/DropIPCLease son LOCALONLY.
El UserClient prepara selectores2 prepare,3 query,4 commit y5 cancel, además de los
metadatos0/1. Query devuelve eco136 mientras está ejecutándose o reporte192 cuando
la frontera está lista. Un error después de consumir un comando invalida la sesión
y cancela su propietario. El ACK de prepare/cancel no declara arranque terminado,
restauración ni CLEAN. Se asigna la salida antes de iniciar mutaciones, y no hay
reenvío automático. Durante la propiedad del lease, los helpers de registros y
bulk solo admiten I/O desde el dispatcher; también se bloquean accesos ordinarios
tras fallo o commit, hasta un futuro traspaso de propiedad expresamente autorizado.

`archer_boot_commands_enabled=false` bloquea estas entradas tanto en el UserClient
como en el puente interno. La política Team/App ID sigue vacía y los pins de la app
siguen vacíos. Configurar identidad para probar metadatos no activa arranque por
sí solo. Start no inicia el coordinador ni publica una interfaz Ethernet.

En Swift, BootBoundaryMessage valida el reporte y su binding antes de convertirlo
a BootBoundaryReport. BootCommitRequest solo se construye desde un recibo CLEAN
emitido por el almacén tras sus sincronizaciones; conserva el nonce original y
consume el recibo una sola vez. No hay adopción de ese recibo desde disco.
El adaptador IOConnect202 sigue limitado a metadatos: aún no envía estos comandos.

Validación:218 comprobaciones Swift nuevas, fixture192 generado independientemente
con Python struct.pack,192 truncamientos y pruebas de campos inválidos. Un proceso
C++ con ASan/UBSan recibe el prepare emitido por el almacén Swift, simula la secuencia
completa de212 paquetes, genera el reporte, recibe el commit después del fsync CLEAN
y rechaza su repetición sin nuevas acciones del bus. El simulador incluye el contador
de sesión. La prueba usa pipes y archivos temporales reales; no ejecuta un UserClient
DriverKit ni demuestra autenticación de una extensión instalada.

Se prueban también reclamación única, exclusividad de I/O, lease/nonce/época ajenos,
commit temprano, digest DIRTY reutilizado, generaciones incorrectas, cancelación y
cierre. Un reporte sintético que marque el propietario como verificado no permite
commit si el coordinador todavía no alcanzó su frontera real. Regresiones:891 puntos
de fallo de secuencia, RX,212 barreras/636 esperas de retiro del dispatcher,10000
mutaciones IPC,160 pruebas Swift IPC,105 del almacén,91 del conector y31 de app.
DEXT y app compilan ARM/Intel; bundles y firma local de la app verificados.

Pendiente: adaptador anfitrión de control con negociación/deadlines, conexión firmada
real, activación revisada y recuperación fría DIRTY. Luego quedan radio/supplicant
persistentes, colas Ethernet y pruebas de sistema. No se alteró el ledger de
investigación ni se transmitieron paquetes, se instaló una extensión o se accedió
al USB. Progreso de investigación:66/100.
