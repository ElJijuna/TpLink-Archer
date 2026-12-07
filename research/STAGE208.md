# Etapa208 — correlación de candidato USB, sesión y registro DIRTY

Fecha:2026-12-12. Se añadió `BootRecoveryAssessment.inspect` como composición de
los diagnósticos205–207. Exige un registro DIRTY válido reabierto sin lease activo
y conserva su hash, generación y binding anteriores. Rechaza almacenes vacíos,
CLEAN o con lease activo antes de consultar registros del dispositivo.

`BootUSBObservation.inspectWiFi` no recibe un snapshot construido por el llamador:
consulta su propio inventario antes y después de la operación bajo el mutex del
observador. Solo admite un candidato WiFi que proceda de su secuencia de ausencia.
El registro anterior debe corresponder a la interfaz de su baseline. Un candidato
instalador no entra en la consulta; no se infiere una transición CD→WiFi.

La conexión de metadatos207 mantiene sus controles de identidad/pins, binding,
nonce, contador y duración. El informe debe pertenecer a una interfaz del candidato
y diferir de la interfaz e instancia de servicio anteriores. El registro durable
se vuelve a comprobar tras recibir el informe. Un cambio o desaparición del
candidato durante la consulta, lectura fallida o correlación incorrecta invalida
el observador. La conexión sigue siendo propiedad del llamador; sus errores de
protocolo cierran sus derechos mediante el mecanismo existente207.

La operación es sincrónica y debe ejecutarse en un worker. El mutex conserva la
secuencia durante la consulta, sin sondeos concurrentes que sustituyan el candidato.
No implementa un watchdog que interrumpa llamadas bloqueadas. Las comprobaciones
son muestreadas y secuenciales; no prueban identidad física del mismo adaptador,
ausencia continua, pérdida de alimentación ni exclusión atómica con otras sesiones.

El resultado es un diagnóstico, no un recibo de recuperación. También informa
clasificación desconocida o en ejecución si la recibe: ninguna clasificación
permite borrar DIRTY. Ni el almacén ni el control de boot aceptan este resultado
como admisión. No se escriben archivos de estado ni se reutilizan leases.

Validación:58 comprobaciones de composición con registro temporal y fsync real,
inventario/IOKit simulados. Incluyen binding incorrecto, misma instancia anterior,
instalador, desaparición/sustitución, error de inventario, respuesta corrupta,
lease activo, almacén vacío/CLEAN, conservación de bytes DIRTY y rechazo de otro
prepare. Pasan además51 pruebas del observador USB,230 del informe,117 del almacén,
90 del runner y91 del conector. Se extrajo el backend simulado207 a un fixture
compartido; la suite original mantiene sus230 comprobaciones.

Aplicación compilada para ARM/Intel y firma local verificada. El DEXT no cambió
ni se recompiló; solo se recompiló el modelo C++ de pruebas de observación/control.
No se abrió una conexión IOKit real ni se leyó el inventario real en esta etapa;
no hubo USB/TX, expulsión ni reconexión. La UI no usa el evaluador. Gates y pins
continúan deshabilitados/vacíos, y el ledger de investigación permanece intacto.

Pendiente: validar el endpoint firmado con hardware y definir las condiciones de
autorización y la transacción durable que archive DIRTY. El diagnóstico no resuelve
por sí mismo recuperación tras pérdida del baseline ni commit remoto incierto con
CLEAN persistido. La recuperación completa y la interfaz de red siguen pendientes.
Investigación66/100, sin incremento por pruebas simuladas.
