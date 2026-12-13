# Etapa212 — conexión de reserva y retención del almacén

Fecha:2026-12-12. BootControlConnection incorpora reserveRecovery y las fases
recoveryReserving/recoveryReserved/recoveryUncertain. Usa el mismo hello, nonce,
contador y conexión retenida que el control normal; valida los pins e identidad
antes/después de solicitar7 y comprueba el recibo248 exacto mediante el codec211.
No cambia de conexión ni reinicia contadores tras reservar.

BootSessionStore.recoveryClaim produce únicamente los88 bytes del registro DIRTY
reabierto, sin lease activo y con generaciones suficientes. El claim opaco se
vincula al objeto concreto del almacén y hash exacto del registro; ni siquiera una
copia idéntica en otro directorio puede validarlo. No es BootRecoveryAuthorization
y no se acepta en recover. No escribe el diario ni emite un lease nuevo.

La conexión conserva el almacén, claim y presupuesto de la reserva. Tras recibir
el informe vuelve a validar el registro y la identidad, descuenta todo el tiempo
desde el envío y comprueba el lifetime. No expone el ticket a la UI. El llamador
puede consultar el presupuesto restante; cualquier error/expiración cierra sin
reintentar. No hay timer autónomo de reserva ni interrupción forzada de RPC.
Todas estas operaciones son sincrónicas y deben pertenecer a un worker.

Si7 llegó a enviarse, un fallo posterior queda recoveryUncertain. Se conservan el
resultado incierto y el error de cierre. El almacén no se libera hasta que el
cierre SDK realmente retorna, incluso tras una respuesta tardía o un error de
cierre. Ese retorno solo retira la llamada anfitriona: no certifica restauración
nativa ni libera DIRTY. No se consume dos veces el derecho de IOServiceClose.

Mientras está reservada la conexión, begin normal y reservas duplicadas se
rechazan antes de enviar otro comando. No se añadió activación8 en el flujo de
BootControlConnection, emisor de autorización ni entrada de recuperación en el
runner. El vínculo entre diagnóstico, reserva y transacción durable todavía debe
completarse sin permitir tickets construidos por el llamador.

IOKitBootRecoveryControlBackend añade transporte acotado para7/8 y delega0–5 al
backend anterior. recoveryCommandsAvailable y bootCommandsAvailable siguen false;
policy/pins y gates nativos tampoco se habilitaron. Su rama SDK se compiló, no se
probó con un UserClient real. La UI no llama a la nueva conexión.

Validación:70 comprobaciones nuevas con IOKit simulado y archivos temporales reales.
Cubren gates, recibos alterados/cortos, RPC fallido, identidad cambiada, recepción
tardía, modificación externa del diario, registro vacío/activo, claim clonado,
reintentos rechazados y ausencia de escrituras del diario. Una referencia débil y
flock verifican que la reserva exitosa conserva el almacén aunque el llamador lo
suelte, y que lo libera solo después del cierre bloqueado. Otro caso detiene el
lifetime durante el RPC y retiene los recursos hasta recibir/cerrar realmente.

Pasan90 comprobaciones del control normal,117 del almacén y95 de transacción,
incluida la prueba negativa de que no hay emisor de prueba en producción. App
ARM/Intel compilada y firma local verificada. DEXT sin cambios/no recompilado.
No hubo inventario real, IOServiceOpen, USB, TX o instalación; ledger histórico
intacto, investigación66/100.

Pendiente: emisor ligado a la conexión reservada y a ese mismo almacén, activación
y traspaso dentro del worker con plazos/retirada, y validación firmada con hardware.
La recuperación real y la interfaz de red siguen deshabilitadas.
