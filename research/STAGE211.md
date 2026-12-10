# Etapa211 — protocolo de reserva/activación y presupuesto entre procesos

Fecha:2026-12-12. Se implementaron formatos version1 separados del comando136:
reserva(tag8,224 bytes), recibo(tag9,248 bytes) y activación(tag10,152 bytes).
La reserva contiene la consulta de sesión y los88 bytes de hechos del registro
anterior; el recibo los devuelve exactamente junto con ticket16 y grant nominal
de2,000,000µs. Activación contiene el prepare nuevo y el ticket. Los decodificadores
C++/Swift comprueban tamaño, magic/versión/tag, campos, generación y tipo; rechazan
truncaciones, grants distintos y tickets nulos. No incluyen direcciones de registro,
firmware libre ni comandos USB arbitrarios.

UserClient reserva los selectores7/8, comprueba autorización del sistema en cada
llamada y conserva la misma secuencia de contadores que hello/metadatos/boot.
7 decodifica y consume la consulta antes de llamar a ReserveBootRecovery;8 consume
el prepare antes de ActivateBootRecovery. La identidad/nonce reales provienen del
proveedor y de los ivars privados del UserClient. Las validaciones y lecturas
frías de210 no se sustituyen por datos enviados por el cliente.

La respuesta de activación es un eco exacto152 preasignado antes de iniciar boot.
El recibo de reserva se codifica tras obtener el ticket. Si fallan operación,
codificación o asignación de esa respuesta, el UserClient se cierra y abandona su
reserva/propietario; no repite la operación ni declara restauración. Los datos del
registro anterior siguen siendo claims del anfitrión autorizado, no una prueba
nativa del contenido del disco.

El grant es el presupuesto nominal concedido al crear la reserva, no una lectura
del reloj DriverKit que deba compararse con el del anfitrión. BootRecoveryBudget
valida el eco exacto y fija el deadline local en envío+2s. Descuenta así todo el
RPC, cola y lectura, incluyendo tiempo anterior a la emisión de la reserva. Es
conservador y puede agotar el plazo local antes del nativo. La activación nativa
siempre vuelve a comprobar su propio plazo. Overflow, recepción tardía o reloj
local regresivo invalidan el presupuesto; no revive si se restituye el reloj.
No se interrumpen RPC/fsync bloqueados ni se resuelve suspensión con este helper.

Los codecs y el presupuesto no certifican transporte autenticado ni emiten
BootRecoveryAuthorization. La conexión IOKit de la app/worker todavía no usa7/8,
el emisor de autorizaciones no existe en producción y el diario sigue bloqueado.
Los gates recovery y commands permanecen false tanto en UserClient como en el
proveedor; activar exige habilitar ambos. Team/App y pins siguen sin configurar.
No se añadió un botón ni se activó ninguna capacidad.

Validación:643 comprobaciones C++ con ASan/UBSan y656 Swift. Tres fixtures binarios
generados con struct Python independiente, bounds/tipos/grant/eco y reloj. La prueba
integrada usa pipes entre Swift y el núcleo C++: reserva1 → recuperación durable
DIRTY con autorización de prueba → activación2 →212 paquetes/174 BB simulados →
frontera3 →CLEAN sincronizado →commit4. Se usan archivos temporales y fsync reales;
los relojes, transporte, controles fríos y USB son simulados. La autorización solo
se obtiene compilando el test con ARCHER_BOOT_RECOVERY_TESTING.

Pasan también222 comprobaciones de reserva210,95 de transacción209,90 del runner
y91 del conector. DEXT y app compilados ARM/Intel; bundles y firma local de la app
verificados. El handler SDK se compiló, no se ejecutó mediante un UserClient real.
No se instaló DEXT ni hubo inventario real, IOServiceOpen, USB o TX. Ledger histórico
intacto; investigación66/100.

Pendiente: conexión de recuperación con pins, emisor de autorización ligado al
almacén y la reserva viva, integración del worker/retirada y validación firmada con
hardware, suspensión y terminación. CLEAN incierto y pérdida del baseline continúan
fuera del flujo DIRTY preparado. Esta etapa no habilita una interfaz de red.
