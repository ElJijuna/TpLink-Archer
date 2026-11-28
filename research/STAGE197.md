# Etapa197 — coordinador de arranque DriverKit

Fecha:2026-11-28. Resultado: coordinador puro enlazado y validado en simulación;
arranque físico no habilitado, extensión no instalada.

La secuencia integra las ventanas196 y el núcleo195 con la tabla BB de174 escrituras
vinculada al firmware original por hash. La referencia anterior y el port generan
la misma traza de registros, pausas y212 paquetes. Cada fase comparte un espacio de
tickets para rechazar callbacks viejos; un vencimiento del núcleo con completado
retirado ahora permite iniciar limpieza en lugar de dejar una acción pendiente.

La restauración RF precede a la verificación; WLAN permanece abierta hasta demostrar
que RX y sus cancelaciones han terminado. Un drenaje vencido conserva el fallo y no
permite continuar hasta recibir prueba de retirada. El éxito requiere, además, un
recibo persistente CLEAN de la época correcta. Estas pruebas son entradas simuladas:
el coordinador no implementa el dispatcher SDK, temporizadores, drenaje real ni
almacenamiento durable. Su contrato exige completado terminal y retirada de recursos,
no basta con recibir bytes de USB. No hay RPC de inicio ni descarga desde Start.

Validación:891 puntos de fallo inyectado en la secuencia completa, cancelación con
petición pendiente, callback duplicado, transferencia corta, plazo agotado, recibos
incorrectos, desconexión y comparación exacta de la referencia. Pasaron ASan/UBSan,
las tres pruebas Python de vinculación,101 fallos del núcleo y1576 fallos ciertos/
inciertos de ventanas. El bundle y los símbolos se verificaron en ARM/Intel con el
SDK DriverKit27.2; el destino24.0 no demuestra compatibilidad física.

No se emitieron transferencias USB ni tramas de red. No se repitieron ensayos de
radio, no se tocaron sus reservas y no se instalaron extensiones. El hito físico
sigue siendo189/190 (WPA2, DHCP, ARP e ICMP auditados). El progreso global de
investigación permanece66/100: todavía faltan runtime de arranque, supplicant y
criptografía persistentes, colas Ethernet, firma/activación y pruebas del sistema.
