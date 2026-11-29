# Etapa198 — dispatcher de arranque y temporizador DriverKit

Fecha:2026-11-28. Resultado: dispatcher conectado al transporte y enlazado ARM/Intel;
arranque físico todavía deshabilitado y extensión no instalada.

`DriverBootDispatcher` entrega una acción por turno de la cola Default. Los controles
usan el transporte existente con plazo de200ms; los paquetes de firmware se envían
por OUT07 con plazo de2s. Después de cada control se devuelve la cola, y las pausas
usan `IOTimerDispatchSource` con CLOCK_UPTIME_RAW, sin sleep ni polling ocupado.
El temporizador se crea bajo demanda; Start no lo programa ni inicia el arranque.

Un callback USB terminal permite guardar el resultado y pedir Cancel de su OSAction,
pero no avanzar. Solo la confirmación de Cancel, con slot liberado y resultado
terminal retenido, permite completar esa acción del coordinador. SubmitBulk devuelve
ahora el ticket reservado incluso en error: ese ticket puede seguir siendo dueño
de recursos y no autoriza reenvío. Si AsyncIO devuelve un error incierto se exige
Abort síncrono del pipe antes de retirar el callback; si falla, se cierra la admisión
y los recursos quedan retenidos hasta Stop/Close y confirmación de cancelación.

La cancelación se registra primero y su Abort se difiere al siguiente pump. Esto
cubre la llegada reentrante durante SubmitBulk sin solapar una restauración con la
entrega pendiente. Un temporizador adelantado se rearma; un error al programarlo
se entrega como fallo, no como pausa completada. No se reenvía ningún paquete.

Stop abandona el coordinador, cancela el origen del temporizador y después su
OSAction, y espera ambas confirmaciones, las tareas encoladas y los buffers USB
antes de finalizar el servicio. Un fallo de Cancel conserva recursos; no fuerza su
liberación. Estos caminos SDK se compilaron, pero no se ejecutaron en hardware.

Validación en host con ASan/UBSan:212 barreras terminal/retirada y636 comprobaciones
con ACK retenido, envío fallido antes/después de reservar, entrega corta, Abort no
confirmado, controles fallidos, error de temporizador, callback adelantado,
cancelación normal/reentrante y Stop con petición activa. También pasan la traza
completa de197 con891 fallos, transporte,15 escenarios de ciclo de servicio y las
tres pruebas Python de vinculación. El verificador del bundle comprueba ARM/Intel,
plataforma, dependencias, identidad USB y que las nuevas entradas de control sean
LOCALONLY; el callback tipado del temporizador es la excepción requerida por SDK.

No existe todavía propietario durable/fence ni productor de recibos de drenaje RX.
Por ello no se añade BeginBoot ni llamada automática desde Start, y await_drain /
await_commit no fabrican recibos ni avanzan por sí solos. La integración física,
las carreras reales de callbacks y el cierre bajo fallos del SDK siguen pendientes.
No se hicieron transferencias USB, envíos de red ni instalaciones en esta etapa.
El progreso de investigación permanece66/100. El próximo paso es implementar el
propietario persistente y el drenaje antes de permitir el arranque completo.
