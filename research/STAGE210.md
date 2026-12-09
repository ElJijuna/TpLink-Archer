# Etapa210 — reserva nativa de recuperación, sin endpoint público

Fecha:2026-12-12. Se implementó `DriverBootRecoveryReservation` y los métodos
LOCALONLY `ReserveBootRecovery` y `ActivateBootRecovery` del proveedor DriverKit.
No se añadieron selectores a UserClient: sigue rechazando cualquier selector>6.
El gate nuevo `archer_boot_recovery_enabled=false` bloquea ambos métodos; activar
también exige el gate de comandos de boot, que continúa false.

El puente deriva binding/época/instancia de la interfaz viva y recibe el nonce
del futuro llamador autorizado dentro del proceso. Comprueba transporte inactivo,
sin peticiones, acciones, llamadas de control o bombeo pendientes, boot idle y
propietario idle. Lee los seis registros fijos mediante el lector existente;
no acepta controles enviados por el anfitrión. Vuelve a comprobar binding e
inactividad antes de crear la reserva. Su ticket16 aleatorio proviene de
`read_random` del SDK y no se escribe en logs/disco.

El núcleo exige clasificación fría, lectura de hasta1.5s y terminación de lectura
de hace como máximo10ms. Vincula ticket, sesión nueva y los hechos del registro
anterior: binding, lease, generación y digest. Esos hechos anteriores son claims
del anfitrión confiable, no una certificación nativa del sistema de archivos.
El bloque anterior de88 bytes es un formato interno acotado, no un protocolo RPC
versionado ni una autorización accesible a aplicaciones externas.

La reserva queda held por2s de reloj nativo. Mientras está held bloquea lecturas,
escrituras, bulk y prepare ajenos, incluso desde el bombeo. Consumirla requiere
ticket exacto, misma sesión, contador posterior, lease/digest nuevos y generación
anterior+1. Después solo permite el prepare exacto consumido y se traspasa al
propietario normal de boot. El motor vuelve a aplicar sus guardas de arranque.
No se escribe CLEAN ni se omite la frontera o commit normales.

Caducidad, retroceso del reloj, drop por el nonce propietario o Stop no liberan
la reserva para otro intento en la misma instancia. Caducidad se verifica al
intentar consumir, sin temporizador de liberación automática; held continúa
bloqueando IO si nadie actúa. Tras fallo/consumo solo el bombeo interno puede
realizar IO de boot/retirada autorizado por las guardas existentes del propietario.
Se conservan las barreras de cancelación y retiro; no se liberan recursos por plazo.

Se alineó el límite de generación con el almacén: deben quedar incrementos para
DIRTY nuevo y CLEAN posterior. También se rechaza reservar cuando el contador ya
no deja el mínimo para prepare, frontera y commit; no garantiza consultas pendientes
ilimitadas. El diario de recuperación209 sigue deshabilitado en producción y no
hay emisor anfitrión de autorización ni integración con el worker/UI.

Validación:222 comprobaciones C++ nuevas con ASan/UBSan, incluyendo frío/inactividad,
binding/nonce, tickets, plazo/reloj, drop, único consumo, unión con DriverBootOwner,
prepares distintos y88 truncaciones del bloque anterior. Pasan95 comprobaciones
de transacción Swift (dos nuevas del límite de generación),218 de frontera,
la suite de propietario,212 barreras/636 ACK retenidos del dispatcher y90 del
runner. El núcleo se ejercita con datos simulados; los métodos SDK se compilaron,
no se ejecutaron en un controlador instalado.

DEXT sin firmar y app con firma local compilados para ARM/Intel; bundles verificados.
No hubo inventario real, IOServiceOpen, solicitud USB ni TX. No se instaló extensión,
se expulsó CD o se pidió reconectar. Ledger histórico intacto; investigación66/100.

Pendiente: diseñar el protocolo autenticado/contadores y recibo de reserva para
UserClient, presupuestar su vida restante entre procesos sin comparar relojes
absolutos distintos, vincularlo al almacén y habilitar el emisor de autorizaciones.
Después queda validar con driver firmado y hardware. Los controles fríos siguen
sin certificar pérdida de alimentación o identidad del firmware por sí solos.
