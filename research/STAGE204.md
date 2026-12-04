# Etapa204 — control anfitrión completo y plazos sin liberar recursos prematuramente

Fecha:2026-12-03. Resultado: backend de control de la aplicación implementado,
flujo completo probado con el núcleo C++ simulado y app compilada ARM/Intel.
No se añadió un botón de arranque a la UI ni se activó acceso al USB.

`BootControlConnection` valida identidad/pins antes y después de abrir y consultar.
Prepare se envía una sola vez tras DIRTY durable y su admisión vinculada al nonce.
Las consultas usan contadores nuevos: un eco136 indica pendiente y un reporte192
validado permite pasar a commit. El commit remoto solo se intenta después de que
el almacén devuelva su recibo CLEAN sincronizado. La respuesta debe ser un eco
exacto y la identidad debe seguir coincidiendo para declarar bootstrap completo.
Esto no significa asociación WiFi, dirección IP ni interfaz Ethernet publicada.

Errores de prepare/reporte conservan DIRTY. Una vez iniciada la transacción de
persistencia CLEAN, un fallo se clasifica como commitUncertain, incluso si no se
sabe si llegó a quedar escrito. durableCleanWritten y remoteCommitAttempted separan
lo confirmado sobre disco del intento de entrega. No se revierte CLEAN tras perder
el ACK ni se vuelve a enviar prepare/commit. Cancel devuelve cancelRequested:
su ACK no certifica restauración ni permite escribir CLEAN. Cerrar una conexión
incompleta abandona su lease; el propietario DriverKit203 se encarga de cancelarlo.

`BootControlRunner` ejecuta el flujo en un worker, consulta con espera interrumpible
y entrega un solo resultado en la cola de callbacks (main por defecto). Usa tiempo
monótono, límites válidos y un reloj/planificador sustituible en pruebas. Comprueba
el plazo en los puntos de avance, además del temporizador independiente, para no
depender solo de que el callback de timer haya sido despachado. Un runner no acepta
otro trabajo mientras el anterior conserve una llamada o cierre nativo pendientes.

Un timeout/cancelación publica el resultado sin esperar a que vuelva una llamada
bloqueada. No interrumpe por la fuerza el RPC ni el fsync ya admitidos, ni afirma
que no produjeron efectos. Conserva conexión, referencias y almacén hasta que esas
operaciones y su cierre realmente retornen; una respuesta tardía no admite otro
comando ni reemplaza el resultado publicado. lastPhase, workerRetired y errores de
cierre permiten distinguir publicación del resultado y retirada del worker. Esa
retirada anfitriona no es una prueba adicional de que el DMA del dispositivo haya
terminado: el controlador mantiene sus propias barreras203.

Tras éxito confirmado se devuelve BootControlSuccess, que conserva la conexión y
el lock del almacén para un futuro traspaso al controlador de radio/red. Su cierre
explícito o por deinit es asíncrono y consume cada derecho una sola vez; closeResult
solo aparece cuando el cierre retorna. No se implementó todavía el traspaso al
supplicant o a las colas de red.

`IOKitBootControlBackend` implementa las llamadas tipadas2/3/4/5 y tamaños136/192.
Su disponibilidad de control es false y BootControlPolicy.compiled está deshabilitada
con pins vacíos. Son gates independientes de los metadatos y del gate nativo203,
que también permanece deshabilitado. Los pins de control deben corresponder a una
versión firmada compatible; no hay negociación dinámica de capacidades con el
UserClient. La UI no instancia este backend ni el runner.

Validación:90 comprobaciones nuevas. Incluyen ecos pendientes sin repetir OUT,
respuesta incorrecta, identidad cambiada, cancelación, fallo de persistencia,
pérdida/corrupción del ACK de commit, plazos inválidos y vencimiento antes de admitir
el worker. Se bloquean deliberadamente apertura, prepare, commit, cierre y fsync;
se comprueba resultado único, recursos retenidos, rechazo de trabajos solapados,
ningún avance tras la respuesta tardía y ningún commit después de un fsync tardío.
Los casos complejos usan un reloj determinista; también se prueba el temporizador
real del sistema y la comprobación directa del reloj monótono.

La integración completa usa archivos temporales con F_FULLFSYNC/fsync y un proceso
C++203 con ASan/UBSan: el runner Swift persiste DIRTY, entrega prepare al simulador,
valida su reporte, persiste CLEAN y entrega commit. El resultado conserva su sesión
hasta el cierre explícito. No interviene IOServiceOpen real ni un UserClient instalado.
Regresiones:91 pruebas de conector,105 de almacén,218 de frontera,160 IPC Swift,
31 de app y las pruebas C++ IPC/propietario. App universal y firma local verificadas;
el código nativo DriverKit no cambió ni se recompiló en204.

Pendiente: recuperación fría de DIRTY, manejo validado de suspensión/terminación,
publicación de estados/acciones en la UI, conexión firmada real y activación revisada.
Después siguen radio/supplicant persistentes, colas Ethernet y contraste de sistema.
No se instaló una extensión ni se accedió al USB/transmitió red. El ledger de
investigación permanece intacto. Progreso de investigación:66/100.
