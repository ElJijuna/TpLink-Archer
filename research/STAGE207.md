# Etapa207 — canal de observación de controles vinculado a sesión

Fecha:2026-12-12. Se implementó el selector6 de UserClient para observar los seis
registros fijos de arranque. Su respuesta tiene176 bytes, tag7 y una cabecera de
metadatos vinculada a registryID, época, instancia, nonce y contador consecutivo.
Incluye clasificación, cantidad6, valores y duración de lectura. No contiene
lease, digest de admisión ni capacidad para ejecutar direcciones arbitrarias.
El decodificador normal de comandos136 y el de frontera192 no se reutilizan como
decodificadores de este informe; el nuevo formato tiene validación independiente.

`CopyIPCControls` es LOCALONLY. El UserClient exige autorización del sistema,
comprueba la sesión y consume el contador antes de ejecutar la observación.
El proveedor vuelve a comprobar binding/nonce y exige boot/propietario inactivos,
sin peticiones bulk, acciones, control o bombeo pendientes. Solo entonces llama
al lector fijo existente `ReadBootControls`; repite la comprobación de binding al
terminar. Son lecturas secuenciales, no una instantánea atómica del hardware.
No escribe registros, resetea, descarga firmware ni modifica el lease.

El formato obliga a que la clasificación coincida con los valores y rechaza
sentinelas de inaccesibilidad o una duración mayor de1.5s. Puede describir controles
fríos, en ejecución, chip/cut no compatible o desconocidos. `coldControlsOnly`
no certifica pérdida de alimentación, identidad del firmware ni seguridad de
reinicio: no se convierte en autorización de recuperación.

En Swift, `BootMetadataConnection.observeBootControls()` valida respuesta exacta,
binding/nonce/contador e identidad firmada/pins antes y después de consultar.
Comparte contador con las consultas de metadatos. Error, respuesta distinta,
identidad cambiada, retroceso del reloj o consulta que tarde más de2s cierran la
conexión sin repetirla. La comprobación de duración es posterior a la llamada
sincrónica: no interrumpe un RPC bloqueado ni promete notificación inmediata de
timeout. Se debe invocar desde un worker; la UI no la usa todavía.

El backend IOKit solo admite0/1/6 y mantiene `observationAvailable=false`.
Los pins siguen vacíos. `archer_boot_observation_enabled=false` se comprueba tanto
en el UserClient como en el proveedor y es independiente del gate de comandos de
boot, también false. La política de Team/App continúa sin configurar. No hay
conexión firmada real, instalación, aprobación de extensión ni activación de USB.

Validación:230 comprobaciones Swift nuevas y pruebas C++ con ASan/UBSan, fixture
Python independiente,176 truncaciones, campos de metadatos, clasificación,
sentinelas y duración. Se simularon identidad cambiada, contador compartido,
errores/cierre sin repetición y duración anfitriona vencida. Pasan además91 pruebas
del conector,90 del runner,218 de frontera,160 IPC Swift y las suites C++ de
clasificador, IPC y propietario. DEXT y aplicación compilados para ARM/Intel;
bundle DEXT y firma local de la app verificados. DEXT sin firmar y no instalado.
Los ensayos de endpoint son simulados; el handler nativo solo se compiló.

La nueva lectura real de IORegistry sigue mostrando un instalador0bda:1a2b.
Solo se leyó el registro del sistema: no se ejecutó el selector6 ni ninguna
solicitud USB/TX. No se expulsó el CD ni se pidió una reconexión. El ledger de
investigación no cambió. Progreso66/100.

Pendiente: validación del endpoint firmado con hardware y correlación entre
ausencia muestreada, candidato USB y servicio autenticado. Después podrá diseñarse
una transición durable que archive DIRTY sin adoptar el lease anterior. La
recuperación completa y el uso del Archer como interfaz de red siguen pendientes.
