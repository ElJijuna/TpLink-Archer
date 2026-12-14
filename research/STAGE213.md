# Etapa213 — permiso sellado, recuperación durable y activación

Fecha:2026-12-13. Se unió la reserva212 con la transacción209 y la activación8.
BootControlConnection.activateRecovery solo opera sobre su almacén retenido,
claim y presupuesto originales. No acepta tickets, bindings ni recibos aportados
por el llamador. Un permiso sellado, con constructor restringido al archivo de la
conexión, vincula ese mismo almacén, claim, binding/nonce vivos y deadline original.
El permiso no sale de activateRecovery y solo se consume una vez.

BootSessionStore.authorizeReservedRecovery vuelve a comprobar DIRTY, ausencia de
lease activo, objeto/hash exactos y permiso ligado al mismo almacén. Durante la
emisión se comprueban identidad, lifetime y presupuesto de la conexión retenida.
La autorización conserva el deadline absoluto local de211: no renueva los2s al
emitirse ni al comenzar fsync. El orden de mutex es conexión→almacén→permiso; el
callback no vuelve a adquirir el mutex de la conexión.

Después se archiva el DIRTY anterior y se sincroniza el nuevo. Solo tras retornar
recover se emite la admisión nueva y se envía activación8 una vez, con el contador
siguiente y el ticket de la reserva privada. Se exige eco152 exacto, identidad y
plazo vigentes. El estado pasa a prepared y continúa por pollBoundary/commit normales
en la misma conexión. Commit exige el mismo almacén retenido. No se omite la frontera
de boot ni se declara CLEAN desde el recibo de reserva.

Los indicadores separan inicio de persistencia, retorno confirmado del nuevo
DIRTY e intento de envío8. Expiración durante fsync deja la instancia envenenada y
no envía8, aunque el nuevo archivo pueda haberse instalado. Un stop justo después
de persistir conserva DIRTY confirmado sin activar. ACK8 perdido/corrupto o tardío
conserva recoveryUncertain y no permite repetir. Si falla el ACK del commit final,
commitUncertain tiene prioridad y no se revierte CLEAN ya durable.

El emisor está implementado pero deshabilitado en producción: tanto authorize
como recover y activateRecovery exigen recoveryTransactionsAvailable, que sigue
false sin ARCHER_BOOT_RECOVERY_TESTING. Backend, policy/pins y gates nativos siguen
deshabilitados/sin configurar. No existe entrada de recuperación en el runner ni
acción UI. Son métodos sincrónicos para un worker; todavía no publican un timeout
asíncrono de recuperación ni interrumpen fsync/RPC bloqueados.

Las pruebas CLI compilan ahora el conjunto Boot*.swift como un único módulo
Foundation/IOKit, igual que sus tipos internos en la app, evitando listas parciales
de dependencias que ya no incluían el permiso sellado. No se incluyó UI en esos tests.

Validación:64 comprobaciones nuevas de activación. Incluyen permiso vencido,
identidad cambiada durante emisión, expiración/fallo/stop durante persistencia,
ACK8 fallido/corrupto/tardío, único envío, cierre único y CLEAN incierto final.
La integración usa la conexión anfitriona real de este código, archivos temporales
con fsync real y el proceso C++ con ASan/UBSan: reserva→emisor sellado→recuperación
durable→activación→212 paquetes/174 BB simulados→frontera→CLEAN→commit.
Controles, relojes, IOConnect y USB siguen simulados.

Una prueba negativa del compilador impide construir el permiso desde otro archivo.
Pasan también72 comprobaciones de conexión (dos nuevas del gate de activación de
producción),95 de transacción,117 de almacén,90 del control normal,91 del conector
y643/656 de protocolo C++/Swift. El emisor de prueba separado continúa ausente al
compilar sin el flag. App ARM/Intel y firma local verificadas; DEXT sin cambios.

No hubo inventario real, IOServiceOpen, USB, TX, instalación o cambios en el ledger
histórico. Investigación66/100. Pendiente: entrada del worker con plazos, resultado
único y retirada para todo el flujo de recuperación, y validación firmada con
hardware/suspensión/terminación. El Archer aún no se publica como interfaz de red.
