# Etapa214 — recuperación integrada en el worker

Fecha:2026-12-13. Objetivo concluido en software: integrar la recuperación completa
en el worker existente, sin activar USB real. `BootControlRunner.startRecovery`
usa el mismo job, exclusión y resultado que el arranque normal. Ejecuta reserva,
emisor sellado, transacción durable, activación, polling, frontera y commit dentro
de la cola de trabajo. Recibe el mismo almacén y conserva la conexión/contador.

El watchdog general sigue vigente para todo el arranque. Un segundo watchdog se
arma antes de enviar RPC7 y vence en envío+2s. Se desactiva al confirmar ACK8; las
consultas de boot pueden continuar después sin repetir reserva/activación. Los
callbacks tardíos de un timer cancelado no pueden detener ese boot. Se comprueban
también relojes en los puntos de admisión7/8, sin depender solo del despacho de timers.

Cancelación y timeout publican una sola finalización aun con una operación pendiente.
El worker no fuerza interrupción ni libera por plazo: mantiene conexión y almacén
hasta que RPC, fsync y cierre retornan. Otro job normal o de recuperación obtiene
busy hasta el retiro. Una respuesta tardía no admite el siguiente paso ni sustituye
el resultado. Los errores de cierre se conservan incluso tras fallo del constructor.
La liberación del runner propietario cancela su job, sin abandonar el worker.

En éxito se transfiere propiedad a BootControlSuccess, que conserva sesión/diario
para el traspaso futuro y cierra asíncronamente de forma explícita o por deinit.
Se evitó un ciclo de retención: la conexión captura el scheduler directamente,
no el job que contiene el callback/resultado. Una prueba con referencias débiles
comprueba el cierre automático sin que el llamador tenga que invocar close.

Validación:163 comprobaciones nuevas del worker. Recorrido completo con emisor real
del código anfitrión, fsync real y núcleo C++ con ASan/UBSan/USB simulado; respuesta
única; RPC7/8, fsync y cierre bloqueados; cancelación repetida; deadlines de reserva
y general; timer cancelado ya encolado; timer aún no despachado; polling136 con
contadores nuevos; ACK final tardío con CLEAN incierto; error de cierre en apertura
parcial; cancelación por deinit; reapertura de la cola tras retiro y limpieza automática
del éxito. Incluye un watchdog real del sistema mientras RPC7 permanece bloqueado.

Regresiones:90 del control normal,64 de activación,72 de conexión,95 de transacción
y117 de almacén. La prueba de producción habilita deliberadamente policy/backend
simulados pero verifica que el gate de transacción deniega el worker antes de
retener/abrir/enviar IOKit. El emisor de prueba sigue ausente en ese build.
Aplicación ARM/Intel compilada y firma local verificada; DEXT sin cambios/no instalado.

No hubo inventario real, IOServiceOpen, USB, TX o cambios en el ledger histórico.
Investigación66/100: las verificaciones nuevas son de software y no incrementan
evidencia de radio. No se conectó UI ni se habilitó ningún gate.

El punto «integrar la recuperación en el worker» queda terminado. La habilitación
y validación con controlador firmado/hardware, así como WiFi persistente/colas
Ethernet y controles UI, son bloques posteriores. Contrato de uso y pruebas en
`desktop/RECOVERY_WORKER.md`.
