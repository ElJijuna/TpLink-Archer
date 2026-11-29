# Etapa199 — drenaje RX medido para DriverKit

Fecha:2026-11-29. Resultado: productor de recibos RX integrado en el dispatcher y
compilado ARM/Intel. Extensión no instalada; arranque físico aún deshabilitado.

`DriverBootRXDrain` recibe en paralelo por84 y88 con buffers de16384 bytes y plazos
de300ms. Un endpoint con datos se rearma sin esperar al endpoint inactivo. El
silencio exige dos intervalos USB vacíos que se solapen al menos250ms. No se usa
la hora de recepción del callback para extender esos intervalos: el backend guarda
`completionTimestamp` del SDK (tiempo absoluto), y el inicio conservador se toma
tras retornar AsyncIO. La conversión de inicio redondea hacia arriba y la del fin
hacia abajo. Marcas inválidas o futuras no pueden demostrar silencio.

Un timeout con bytes y un paquete de longitud cero se consideran actividad.
Cualquier actividad invalida el silencio anterior. Se descartan buffers completos
sin copiar ni interpretar payloads y se limita el ensayo a1024 completados con
actividad; el1025 provoca fallo. El contador es de buffers USB, no de tramas802.11.
El presupuesto global es3s. El silencio solo es utilizable hasta10ms después del
fin del intervalo común; un resultado o recibo envejecido obliga a observar de
nuevo, o a fallar si se agotó el presupuesto.

Cada resultado espera finalización USB y confirmación Cancel de su OSAction antes
de reutilizar el slot. El vencimiento o la cancelación aborta ambos pipes y espera
su retirada. Un Abort fallido conserva la petición y no produce recibo. Stop
abandona el drenaje; una desconexión nunca autoriza fabricar un recibo de limpieza.
La prueba final exige además cero peticiones, cancelaciones y controles globales.
No significa que una red activa no pueda generar tráfico después de la observación.

El dispatcher entrega ese recibo al coordinador197, que solo entonces puede cerrar
WLAN. Un recibo abortado permite restauración tras la retirada, pero conserva el
fallo y no permite commit. La integración host reproduce arranque/firmware completo,
retiene las confirmaciones RX y comprueba que WLAN sigue abierta; al retirarlas,
restaura WLAN y se detiene en await_commit sin declarar éxito.

Validación ASan/UBSan: endpoints simultáneos, rearmado del endpoint activo,
solapamiento insuficiente, intervalos y recibos envejecidos, callback tardío,
retirada retenida, actividad/ZLP/timeout parcial, plazo, cancelación, Abort fallido,
creación parcial, errores IO/timer, timestamp futuro y límite1025. Pasan además las
pruebas de dispatcher198 (212 barreras y636 confirmaciones retenidas), secuencia197
(891 puntos de fallo), transporte y15 escenarios del ciclo de servicio. Bundle,
plataforma DriverKit y límites LOCALONLY verificados para ARM/Intel.

No se hicieron transferencias USB ni envíos de red. Las pruebas de RX son simuladas;
los timeouts, timestamps, carreras y cancelaciones del SDK aún necesitan contraste
con la extensión instalada. No existe BeginBoot ni arranque desde Start. Falta el
propietario persistente/fence del componente macOS que concede la sesión y confirma
el commit durable; no se añadió acceso a archivos desde DriverKit ni se fabricó
ese recibo. También quedan supplicant/criptografía persistentes, colas Ethernet,
firma/activación y pruebas del sistema. Progreso de investigación:66/100.
