# Etapa209 — transacción durable de recuperación, aún deshabilitada

Fecha:2026-12-12. Se implementó `BootSessionStore.recover` para preparar un lease
nuevo desde un registro DIRTY reabierto sin lease activo. No escribe CLEAN.
Archiva los bytes originales mediante el mecanismo durable existente y enlaza su
SHA256 desde un registro DIRTY con generación incrementada, UUID de lease nuevo,
binding nuevo y nonce nuevo. Solo devuelve el lease tras completar la escritura y
sus sincronizaciones. El commit normal sigue exigiendo el reporte de frontera de
boot; la recuperación de disco no demuestra que el dispositivo haya arrancado.

La entrada es `BootRecoveryAuthorization`, no el diagnóstico208. La autorización
queda vinculada al objeto concreto del almacén, hash/generación/binding originales,
binding de destino y nonce. Es de un solo uso, se consume antes de la primera
escritura y exige plazo vigente y reloj sin retrocesos antes y después de persistir.
No se aceptan interfaz/instancia anteriores, instancia nula, época o ID cero,
nonce inválido/reutilizado, generación agotada, CLEAN ni lease activo. Incluso una
copia exacta del registro en otro almacén no puede consumir la autorización.

Las reservas iniciales2/254 pertenecen al nuevo contexto hipotéticamente autorizado:
no se heredan las secuencias consumidas del contexto anterior. El registro original,
incluido su ledger, queda intacto en el archivo histórico. Esta operación solo será
válida cuando un emisor nativo demuestre y reserve el contexto nuevo. Ese emisor
todavía no existe; ni un informe de controles fríos ni una reconexión lo sustituyen.

Producción mantiene `recoveryTransactionsAvailable=false` y rechaza la operación
antes de acceder al almacén. No hay constructor público ni emisor de autorizaciones.
`_testAuthorizeRecovery` y el gate de transacciones solo existen cuando se compila
con `ARCHER_BOOT_RECOVERY_TESTING`, exclusivamente en el script de tests. La app se
compila sin ese flag. Una comprobación negativa del compilador verifica que el
emisor de prueba no existe en producción; no se añadió ningún ajuste para activarlo.

Si falla persistir o vence la autorización durante fsync, la instancia queda
envenenada y no devuelve un lease/admisión. El disco puede conservar el DIRTY viejo
o el nuevo según el punto alcanzado. Reabrir no adopta ninguno como lease activo,
ni permite prepare automático. No se intenta revertir una escritura ya visible.
El método es sincrónico: debe correr en un worker y no interrumpe un fsync bloqueado.

Validación:93 comprobaciones con autorización simulada, archivos temporales y
F_FULLFSYNC/fsync reales. Cubren archivo exacto, cadena de hashes, ledger viejo
consumido/nuevo inicial, lease nuevo, rechazo del anterior y commit normal posterior;
vínculo al almacén, expiración, reloj, entradas inválidas, overflow,11 puntos de
interrupción y tres terminaciones reales de procesos. Estas pruebas no simulan una
pérdida física de alimentación del almacenamiento. También pasan117 comprobaciones
del almacén,58 del diagnóstico208 y90 del runner. App ARM/Intel compilada y firma
local verificada, con recuperación deshabilitada.

No cambió el DEXT ni se instaló una extensión. No hubo consulta real de IORegistry,
conexión IOKit, USB ni TX. La UI no llama a recover, y el runner normal tampoco.
El ledger histórico de investigación no cambió. Progreso66/100.

Pendiente: emisor de autorización ligado a una reserva nativa de la sesión nueva,
validación firmada con hardware e integración del flujo autorizado en el worker.
La recuperación de CLEAN con commit remoto incierto y la pérdida del baseline
requieren tratamiento separado. Esta etapa prepara la transacción; no habilita
la recuperación real ni convierte el Archer en interfaz de red.
