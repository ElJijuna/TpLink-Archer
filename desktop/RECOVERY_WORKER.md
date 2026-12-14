# Recuperación en el worker

La entrada es `BootControlRunner.startRecovery`. Recibe el servicio, el mismo
`BootSessionStore` abierto y el backend de recuperación. Devuelve `BootControlJob`
sin ejecutar IOConnect o persistencia de recuperación en la cola del llamador.
La preparación/apertura del almacén debe realizarse fuera de la UI si puede bloquear.
La finalización se entrega en `callbackQueue` (main por defecto).

El worker ejecuta reserva → autorización sellada → archivo del DIRTY anterior y
nuevo DIRTY durable → activación → consultas de frontera → CLEAN durable → commit.
Comparte con `start` la exclusión de un único job activo por runner. No hay reintentos
automáticos ni otra conexión para continuar un lease incierto.

Hay dos plazos: el general del job y el de reserva, armado antes de RPC7 desde el
envío+2s. El segundo termina cuando se verifica ACK8; no limita la descarga posterior
de firmware. Las consultas pendientes usan contadores nuevos y espera interrumpible.
Los timers cancelados pueden llegar tarde, por lo que el job valida su estado bajo
mutex y solo publica un resultado. También se comprueba el reloj antes de admitir
operaciones, incluso si un timer todavía no fue despachado.

`job.cancel()` publica cancelación y detiene nuevos pasos. No interrumpe por la
fuerza una llamada ni revierte una escritura ya admitida. RPC/fsync/cierre tardíos
conservan sus recursos hasta retornar. `awaitingRetirement` diferencia resultado
publicado de `workerRetired`; un job solapado obtiene `busy`. Un error de cierre se
conserva en `closeError`, incluso si el constructor no llegó a devolver la conexión.

En éxito, `BootControlSuccess` recibe la conexión comprometida y el almacén para
un futuro traspaso explícito. El retiro del worker no implica cierre de esa sesión:
`success.close()` o su deinit la cierran asíncronamente. `closeResult` solo aparece
tras el retorno del SDK. En fallo, el worker conserva propiedad hasta el cierre.
El retiro anfitrión no certifica retirada DMA, restauración de radio ni liberación
de un lease DHCP: esas condiciones pertenecen al controlador y al flujo de red.

El build de producción rechaza `startRecovery` antes de IOKit. Policy/pins, backend,
transacción y gates nativos continúan deshabilitados. No hay acción UI que lo active.
La validación firmada con hardware es el siguiente bloque del proyecto.

Validación de software:

```sh
bash desktop/test_recovery_worker.sh
bash desktop/test_control.sh
bash desktop/test_recovery_activation.sh
bash desktop/test_recovery_connection.sh
bash desktop/test_recovery_transaction.sh
```

El script de worker habilita la transacción solo en su binario de tests y usa
IOKit/USB simulados, un núcleo C++ con ASan/UBSan y archivos temporales con fsync.
Incluye un timer real de sistema y cierres/RPC/fsync bloqueados deliberadamente.
No requiere contraseñas, sudo, desconexión ni acceso al adaptador.
