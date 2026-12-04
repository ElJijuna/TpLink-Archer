# Etapa206 — observación de ausencia y nueva enumeración USB

Fecha:2026-12-03. Se implementó `BootUSBObservation` con inventario IORegistry
de solo lectura, reloj monótono y backend sustituible para pruebas. No abre el
dispositivo, no expulsa el instalador ni ejecuta transferencias de registro/USB.

El inventario recorre IOService mediante un iterador de registro recursivo válido,
selecciona únicamente 0bda:1a2b y37ad:0104 y registra IDs del dispositivo y de sus
interfaces hijas. Un iterador invalidado, una propiedad necesaria ausente o un
error de IOKit producen error, nunca una lista vacía equivalente a ausencia.
La primera versión con iterador de matching devolvió estado inválido en la prueba
real; se sustituyó por el recorrido de registro y se repitieron las verificaciones.

La secuencia exige comenzar viendo exactamente un dispositivo WiFi que contenga
la interfaz anterior. Después requiere muestras vacías durante al menos5s, sin
intervalos mayores de1s entre muestras; el último vacío debe seguir fresco al
aparecer el candidato. Un salto largo reinicia el intervalo. Un ID nuevo sin esa
secuencia, varios dispositivos, errores o retroceso del reloj invalidan la sesión.
Si reaparece el dispositivo o interfaz anteriores, la observación de ausencia se
descarta. Una sustitución directa del candidato también se rechaza.

Esto es ausencia muestreada, no observación continua ni prueba de pérdida de
alimentación. El candidato puede ser otro adaptador: no se dispone de identidad
física autenticada. Tampoco se correlaciona automáticamente la expulsión del CD
con una interfaz WiFi posterior. No hay recibo de recuperación ni transición de
DIRTY a CLEAN, y ningún consumidor del almacén acepta estos datos como admisión.
Reiniciar la app pierde la secuencia; no se reconstruye desde declaraciones ni
desde archivos editables. La UI todavía no inicia este observador.

Validación:51 comprobaciones con inventario/reloj simulados,117 del almacén y
compilación del nuevo módulo para ARM/Intel con objetivo macOS14. La consulta
real final detectó un instalador y su interfaz; solo es una foto del registro, sin
baseline previo ni demostración de desconexión. Evidencia en
`artifacts/driverkit-stage206-registry.json`. No se pidió reconectar o expulsar.
No se recompilaron los bundles de app/DEXT ni se habilitó el control.

Pendiente: vincular el candidato a una conexión firmada y verificar perfil frío
en el controlador antes de diseñar la transición durable de recuperación. La
ausencia por sí sola no permite borrar DIRTY. No se modificó el ledger de
investigación; progreso66/100.
