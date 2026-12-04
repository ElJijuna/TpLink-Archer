# Integración de red macOS — en desarrollo

El ensayo189 y su auditoría190 comprobaron WPA2, DHCP, ARP y un Echo IP pairwise al gateway. Eso acredita el transporte experimental; todavía no existe una conexión de red persistente utilizable. La etapa192 ya construye el servicio USB como bundle DEXT universal sin instalarlo.

## Primer componente implementado

`include/archer/ethernet_bridge.hpp` convierte Ethernet II del sistema a LLC/SNAP RFC1042 y reconstruye Ethernet desde un MSDU ya autenticado. No asigna memoria, no usa excepciones y recibe buffers con capacidad explícita. El MTU máximo es1500. Admite IPv4/ARP/IPv6 como tipos de paquete; esto no acredita IPv6 por radio. Rechaza VLAN, EAPOL del sistema, tipos no implementados, remitentes ajenos a la estación, reflejos locales, buffers cortos y solapados. Los errores no escriben parcialmente el buffer de salida.

La frontera RX **no autentica**: el llamador debe completar primero CCMP MIC/PN y validar BSSID, dirección y receptor. EAPOL permanece dentro del supplicant. Este componente todavía no está conectado a USB ni a las colas de macOS.

```sh
./driverkit/test_bridge.sh   # ASan/UBSan + compilación universal del test
./driverkit/check_sdk.sh     # compila frontera y cabeceras del SDK para ARM/Intel
```

Verificado con DriverKit SDK27.2 de Xcode, targets de compilación DriverKit24.0. La comprobación SDK genera objetos; **no enlaza, firma, instala ni ejecuta una extensión**. No establece la versión mínima del futuro producto.

## Servicio USB implementado — etapa192

`ArcherUSB` deriva de `IOUserNetworkEthernet`, con proveedor `IOUSBHostInterface`. El matching y la comprobación en Start limitan el servicio a37ad:0104, configuración1, interfaz0, alt0 y el perfil USB2 físico conservado en fixtures. No acepta el instalador0bda:1a2b ni perfiles USB3 todavía.

Start retiene/abre el proveedor, verifica descriptores y adquiere los nueve pipes. Ante fallo parcial limpia los recursos adquiridos. Stop cierra primero la admisión, aborta solicitudes de control y cada pipe, cierra la interfaz y libera los pipes/proveedor. Las cancelaciones de pipes son síncronas. Stop repetido/reentrante no vuelve a liberar recursos. El núcleo de ciclo de vida se ejecuta de forma serial en la cola predeterminada del servicio; no inicia transferencias asíncronas en esta etapa. `ready` solo significa recursos USB adquiridos, nunca asociación ni link-up.

No se llama a RegisterEthernetInterface/ReportLinkStatus, no se carga firmware y habilitar la interfaz devuelve NotReady. Los callbacks obligatorios antiguos del ABI de NetworkingDriverKit están implementados con capacidades limitadas; la compilación suprime solo sus avisos de deprecación. Esto no sustituye la implementación de colas y supplicant.

```sh
./driverkit/test_service.sh
./driverkit/build.sh
python3 driverkit/verify_bundle.py
```

Salida: `build/driverkit/service/ArcherUSB.dext`. El build genera IIG, compila/enlaza para ARM/Intel, crea un ejecutable universal y un plist con matching exacto. No instala ni aplica entitlements. `ArcherUSB/Entitlements.example.plist` es una plantilla de las capacidades que deberán autorizarse con el perfil apropiado, no una autorización concedida.

Pasaron15 escenarios de Start/Stop con fallos inyectados y sanitizadores, incluyendo fallo en cada adquisición, cancelación reentrante y cierre con errores. Se reprodujo el descriptor físico y se comprobaron identidad/plataforma DriverKit/frameworks de ambas arquitecturas. **Start/Stop no se ejecutaron dentro de una extensión instalada**: esa prueba física queda pendiente de firma y activación. No se atribuye funcionamiento de hardware a estas pruebas simuladas.

## Transporte DriverKit implementado — etapa193

El servicio incorpora APIs **LOCALONLY**, utilizables por el futuro motor dentro de la DEXT: `ReadRegister`, `WriteRegister`, `SubmitBulk`, `CopyBulkResult`, `ReleaseBulk` y `GetTransportStatus`. El código generado IIG confirma que no son RPC de acceso externo. Deben invocarse en la cola serial Default; el transporte rechaza otras colas. No existe user client ni invocación desde la app todavía.

- Registros: solicitud vendor05, dirección24 bits repartida entre value/index y anchura1/2/4, como en IOUSBLib. Timeout200ms, contador exacto y little-endian. Las lecturas fallidas/cortas no publican un valor. La primitiva codifica el protocolo; la política de qué registros modificar corresponde al motor de inicialización.
- Bulk: doce slots, buffers DMA preasignados de16KiB, dos buffers de control de4 bytes y una acción por solicitud. Se permiten solo los nueve endpoints verificados. Timeout explícito1–2000ms, sin rearmado ni reenvío automático. El máximo es192KiB+8 de capacidad útil de buffers, además del overhead del SDK.
- Completado: un ticket no reutilizado y una época de instancia dentro del proceso. Cada acción conserva un token inmutable; callbacks duplicados/de otra época o slot se ignoran. RX corto es válido; OUT corto, exceso de longitud o error no se publican como datos correctos. Un consumidor copia el resultado y lo libera explícitamente. La época de callbacks no sustituye el ledger H2C ni valida la antigüedad del payload firmware; eso sigue perteneciendo al motor.
- Cancelación: un slot no se recicla hasta que el handler de `OSAction::Cancel` confirma que sus callbacks finalizaron. Stop cierra admisión, aborta/cierra USB y difiere el Stop heredado hasta terminar los controles y cancelar todas las acciones. Si falla la confirmación de Cancel o Close, conserva los recursos en cuarentena en lugar de forzar su liberación. `GetTransportStatus` expone el fallo al motor futuro; no hay recuperación automática.

```sh
./driverkit/test_transport.sh
./driverkit/test_service.sh
./driverkit/build.sh
python3 driverkit/verify_bundle.py
```

Pruebas ASan/UBSan: codificación diferencial con el transporte anterior, lecturas parciales/error, backpressure, identificadores agotados, callbacks antiguos/duplicados, cuarentena sin confirmación y reciclado tras Cancel. El bundle enlaza para ARM/Intel y mantiene plataforma/matching exactos. El binario probado se conserva en `artifacts/driverkit-stage193-ArcherUSB`.

**Sin contraste físico dentro de una DEXT instalada.** Construir o iniciar este servicio no envía solicitudes de registros/bulk automáticamente ni carga firmware; el llamador del motor debe hacerlo explícitamente en la próxima etapa. No se ha portado todavía ese motor, su política de reservas, los decodificadores/eventos ni el backend criptográfico persistente. No se crea interfaz Ethernet.

## Primera conexión al motor: observación de arranque — etapa194

`ReadBootControls` lee FC/F0/1E0/84/D0/842C mediante el nuevo transporte, en una llamada local serializada. Solo publica el conjunto si todas las lecturas terminan correctamente y el transporte sigue vigente. Rechaza los valores de registro inaccesible conocidos. Devuelve observaciones de chip/cut, controles fríos, controles de firmware en ejecución o estado desconocido. **Ninguna clasificación acredita identidad/liveness del firmware ni autoriza reset, escritura o descarga.** Todavía faltan propiedad exclusiva, validación de imágenes, ventanas WLAN/RF, secuencias, confirmaciones y drenaje del motor completo.

```sh
./driverkit/test_boot_controls.sh
```

La prueba usa los primeros controles leídos en la captura fría188 y un caso de ejecución sintético separado. Verifica sentinelas, cut incorrecto y estados ROM de rechazo. El método no se llama automáticamente desde Start y no se ejecutó sobre hardware en esta etapa. Sigue siendo LOCALONLY y el bundle universal compila/enlaza con él.

## Núcleo de descarga de firmware portado — etapa195

`DriverFirmwareEngine` porta la secuencia de `boot_firmware(..., usb_without_dcpu=true)` a una máquina de acciones sin excepciones, asignaciones dinámicas ni esperas bloqueantes dentro del núcleo. Produce lecturas, escrituras, bulk OUT07 y pausas de10ms; el coordinador debe completarlas explícitamente. Una sola acción pendiente, época/ticket, plazo global30s, hasta100 polls por condición, rechazo ROM4–7 y comprobación exacta de bytes. Una acción fallida/corta no se vuelve a emitir. Una instancia no permite un segundo inicio. Registra mutación y tentativa de reset antes de entregar la escritura, sin afirmar rollback.

`bind_firmware.py` exige el SHA256 del archivo original ya utilizado por el proyecto y usa el generador anterior para producir dos imágenes inmutables con212 paquetes. No modifica seguridad, firmas ni contenido del firmware. La comparación con el header anterior verifica todos los bytes/orden. Un archivo alterado se rechaza antes de escribir archivos generados. El build incorpora las imágenes y enlaza explícitamente las entradas C++ del núcleo para ambas arquitecturas. `GetBoundFirmwarePlan` es LOCALONLY y solo consulta metadatos; no inicia el motor.

```sh
./driverkit/test_firmware.sh
python3 -m unittest discover -s tests -p test_driver_firmware_bind.py
./driverkit/build.sh
python3 driverkit/verify_bundle.py
```

Las pruebas ASan/UBSan comparan todas las operaciones con la rutina anterior sobre un backend simulado, incluyendo los212 paquetes reales vinculados. Pasaron101 puntos de fallo inyectado, rechazo ROM, timeout, cancelación, reloj/plazo, imágenes inválidas y transferencia corta en el último paquete. Dos pruebas Python verifican binding y rechazo por hash. Esto **no representa confirmaciones ROM nuevas obtenidas del hardware**.

**El arranque completo aún no está habilitado.** Faltan las ventanas WLAN/RF con sus restauraciones, la política de propiedad/fence, tablas posteriores, dispatcher/timers que conecten las acciones al transporte y drenaje final. Los controles fríos de194 no conceden esos permisos. Start no llama al núcleo y no existe una API que permita comenzar un reset desde la app. El bundle sigue sin instalarse; no hubo solicitudes USB ni cargas reales en esta etapa.

## Ventanas WLAN/RF portadas — etapa196

`DriverPowerWindows` traslada `with_wlan_io_window`, la identidad analógica y `with_rf_power_window` a acciones sin excepciones ni asignaciones dinámicas. Verifica chip/cut y AID6933, las ocho bases XTAL y el estado activo antes de configurar RF. La entrada del módulo de firmware exige además BB/reset frío antes de las escrituras de potencia; el modo general de prueba permite contrastar por separado la ventana diagnóstica anterior.

El diario acotado guarda cada máscara y su valor original **antes** de entregar la escritura. Restaura en orden inverso, conserva campos ajenos y verifica el valor. Reproduce también el byte original completo de los comandos XTAL, manteniendo sus máscaras. Una restauración fallida no omite las restantes: conserva el primer error y un bitmap de entradas no confirmadas. El resultado solo acredita los campos de ventana, nunca rollback de CPU/firmware ni limpieza de una época.

La restauración puede hacerse de una vez o separada: `close_rf` restaura RF y deja WLAN disponible; `finish_wlan` cierra después de la verificación/drenaje. La espera intermedia pertenece al futuro coordinador. Preserva un enable WLAN que ya estuviera activo. Una cancelación con control pendiente espera su completado/aborto antes de emitir restauraciones. Una desconexión o agotamiento del presupuesto conserva el estado no confirmado en lugar de declararlo restaurado. Apertura y restauración tienen presupuestos propios de30s; las pausas son acciones de10ms y SIO mantiene seis polls acotados.

```sh
./driverkit/test_windows.sh
./driverkit/build.sh
python3 driverkit/verify_bundle.py
```

ASan/UBSan: traza exacta de la rutina anterior en casos válidos con WLAN inicialmente activa/inactiva,1576 fallos ciertos/inciertos, completados SIO tardíos, timeout, selector incorrecto, varias restauraciones fallidas, cancelación y desconexión. Se comprueba que los cambios de firmware del cuerpo **no** se revierten al cerrar la ventana, y que el cierre separado mantiene WLAN hasta la última fase. La entrada fría también se contrasta con la secuencia anterior. Las funciones están enlazadas para ARM/Intel. El binario se conserva en `artifacts/driverkit-stage196-ArcherUSB`.

**La ejecución aún no está habilitada.** El servicio no abre estas ventanas desde Start ni expone una RPC para hacerlo. Un Stop inesperado registra abandono sin afirmar restauración. La etapa197 añade el coordinador puro y la tabla posterior; siguen pendientes el propietario persistente/fence, dispatcher/timers y productor de pruebas de drenaje, además de la prueba de la extensión instalada. No se ejecutó ninguna de estas acciones sobre el USB en esta etapa.

## Orden de implementación restante

1. Servicio USB y ciclo Start/Stop/cancelación implementados y enlazados en192; falta contraste físico con la extensión instalada.
2. Transporte adaptado en193 y núcleo de descarga portado/enlazado en195. Las ventanas WLAN/RF están portadas en196 y el coordinador puro/tablas posteriores en197. Dispatcher/timers están enlazados en198 y el productor de drenaje RX en199. La persistencia anfitriona está en200/202; falta ligarla al propietario del servicio y al canal de comandos, además del contraste físico.
3. Backend de criptografía y supplicant persistente: claves en memoria, PN/secuencias por sesión, rekey, desconexión y limpieza verificada. El backend CommonCrypto actual también necesita un límite de plataforma explícito.
4. Pools y colas Ethernet TX/RX, backpressure y completado de propiedad una sola vez; solo publicar link-up después de asociación/claves/contexto válidos. Integrar el codec de esta etapa.
5. Firma/perfil y activación desde la app. El usuario dispone de Apple ID sin membresía Developer; todavía no se acredita ningún perfil ni entitlement DriverKit. La app diagnóstica con firma local sigue siendo independiente de esto.
6. Contraste del sistema: DHCP del stack, DNS, tráfico sostenido IPv4/IPv6, suspensión/reconexión y hardware Intel. No trasladar los leases de ensayos cerrados a la configuración del sistema.

Apple documenta [NetworkingDriverKit](https://developer.apple.com/documentation/NetworkingDriverKit) como interfaz Ethernet y [el proceso de entitlements](https://developer.apple.com/documentation/driverkit/requesting-entitlements-for-driverkit-development) para su instalación. Este proyecto no instala extensiones ni modifica políticas de seguridad mediante los scripts anteriores.

Evidencia: [etapa191](../research/driverkit-stage191-observation.json) y [etapa192](../research/driverkit-stage192-observation.json) y [etapa193](../research/driverkit-stage193-observation.json) y [etapa194](../research/driverkit-stage194-observation.json) y [etapa195](../research/driverkit-stage195-observation.json) y [etapa196](../research/driverkit-stage196-observation.json).

## Coordinador de arranque — etapa197

`DriverBootSequence` reúne apertura fría, descarga, tabla BB, restauración RF,
verificación de controles, barrera de drenaje, cierre WLAN y confirmación persistente.
Los tickets son únicos entre fases. Un completado solo se entrega al coordinador
cuando el transporte confirma que la petición terminó y su acción/buffer se retiraron.
Cancelación y vencimiento no autorizan restaurar mientras esa petición siga pendiente.
El drenaje exige época coincidente, cero peticiones/cancelaciones/controles pendientes,
250ms de silencio y como máximo1024 descartes. Su presupuesto de3s fuerza fallo;
aun entonces espera prueba de retirada antes del cierre WLAN.

La confirmación final exige un recibo durable CLEAN de la misma época, con2 secuencias
reservadas y254 disponibles. **Los recibos son hechos aportados por un backend de
confianza; esta clase no mide el silencio ni persiste el fence.** No existe todavía
un productor nativo de esos recibos ni una entrada RPC para iniciar el arranque.
Start no descarga firmware. Stop abandona el coordinador sin afirmar restauración.

`sh driverkit/test_boot_sequence.sh` contrasta la traza completa con el código
anterior:212 paquetes y174 escrituras BB,891 puntos de fallo, callbacks duplicados,
cancelación, retirada tardía y barreras de drenaje/commit. ASan/UBSan y compilación
DriverKit ARM/Intel pasan. La tabla BB coincide con el archivo anterior y se vincula
solo desde el firmware con SHA fijado. Ninguna prueba de197 accede al USB.

Evidencia: [etapa197](../research/driverkit-stage197-observation.json).

## Dispatcher y temporizador — etapa198

`DriverBootDispatcher` y `ArcherUSB/BootDispatch.inc` conectan las acciones197 con
Read/WriteRegister, SubmitBulk y un IOTimerDispatchSource sobre Default. Un turno
procesa una acción; controles de200ms, bulk de2s y pausas programadas con uptime.
El resultado USB se conserva hasta la confirmación Cancel de OSAction. **Un ticket
no cero de SubmitBulk, incluso con error, puede seguir siendo dueño de recursos.**
Un AsyncIO incierto requiere Abort síncrono antes de retirar su callback; un Abort
fallido cierra la admisión y conserva recursos hasta el teardown verificado.
Cancelación reentrante difiere Abort al siguiente pump. Stop espera el origen del
temporizador, su OSAction, los trabajos encolados y las peticiones USB antes de
liberar la cola/buffers. Los fallos de Cancel conservan recursos.

```sh
sh driverkit/test_dispatcher.sh
sh driverkit/test_boot_sequence.sh
sh driverkit/build.sh
python3 driverkit/verify_bundle.py
```

Pruebas host:212 barreras terminal/retirada,636 esperas de ACK retenido, fallos de
creación/envío corto/control/timer, cancelación reentrante y Stop. ASan/UBSan y
compilación ARM/Intel pasan. Los callbacks SDK reales todavía necesitan contraste
con la extensión instalada. No se ejecutaron acciones sobre USB en198.

**Arranque no habilitado:** no hay BeginBoot ni llamada desde Start. Falta el
propietario durable/fence y el drenaje RX medido; el dispatcher se detiene en esas
barreras sin inventar recibos. Sigue pendiente supplicant/criptografía persistente,
colas Ethernet, firma/activación y validación del sistema.
Evidencia: [etapa198](../research/driverkit-stage198-observation.json).

## Drenaje RX medido — etapa199

`DriverBootRXDrain` y el backend de `BootDispatch.inc` ya producen el recibo RX de
197. Se reciben ambos IN84/88 en paralelo, con buffers de16KiB/plazos300ms; un
endpoint activo se rearma mientras el otro sigue esperando. El silencio exige
250ms de solapamiento entre intervalos USB vacíos y que el fin común tenga como
máximo10ms de antigüedad. Una confirmación tardía no prolonga el silencio: se usa
el timestamp absoluto de finalización del SDK y el inicio posterior a AsyncIO.
Intervalos/recibos viejos se vuelven a medir. Datos, timeout parcial y ZLP invalidan
el silencio. Presupuesto3s y máximo1024 buffers con actividad, sin analizar payload.

La prueba exige retirada confirmada de ambos slots y cero peticiones/cancelaciones/
controles globales. Timeout/cancelación abortan y esperan la retirada; Abort fallido
bloquea la prueba y Stop abandona sin afirmar limpieza. Solo entonces el coordinador
puede cerrar WLAN. `await_commit` sigue detenido, sin recibo persistente inventado.

```sh
sh driverkit/test_rx_drain.sh
sh driverkit/build.sh
python3 driverkit/verify_bundle.py
```

ASan/UBSan e integración host del arranque completo pasan; se comprueba que WLAN
permanece abierta hasta retirar RX y que después no hay éxito sin commit durable.
La compilación ARM/Intel no demuestra comportamiento físico de callbacks/timeouts.
No hubo transferencias USB ni instalación en199. Falta propietario persistente/fence,
además del supplicant, colas de red, firma y validación del sistema. No hay BeginBoot.
Evidencia: [etapa199](../research/driverkit-stage199-observation.json).

## Persistencia del componente macOS — etapa200

`desktop/ArcherControl/BootSessionStore.swift` implementa el lado anfitrión del
lease persistente. Bloqueo exclusivo, directorio0700/archivos0600, rechazo de
symlink/hardlink/FIFO, SHA256, generaciones monótonas, archivos anteriores
conservados y publicación atómica con F_FULLFSYNC/fsync. prepare solo devuelve
lease tras DIRTY durable; commit exige el reporte de frontera completo y solo
entonces persiste CLEAN con2 secuencias reservadas/254 disponibles. No toca el
ledger de investigación.

Un fallo bloquea la instancia; reiniciar no restaura capacidades. DIRTY no se
readmite, y CLEAN tampoco permite repetir la misma enumeración USB/instancia.
Falta recuperación fría explícita para DIRTY. El formato boot-only aún no gestiona
reservas de red del supplicant. SHA256 detecta corrupción, no autentica al emisor.

```sh
bash desktop/test_session_store.sh
bash desktop/test.sh
bash desktop/build.sh
```

105 comprobaciones del almacén,18 puntos de interrupción y dos terminaciones reales
de proceso pasan sobre archivos temporales; también31 pruebas existentes de app.
Compilación universal y firma local ad hoc completadas. El almacén aún no se abre
desde la UI ni está enlazado al controlador: falta el canal autenticado y su ligadura
a la sesión viva, además de recuperación, supplicant y colas de red. No hay BeginBoot
ni instalación/transferencias USB en200.
Evidencia: [etapa200](../research/driverkit-stage200-observation.json).

## Protocolo y UserClient de metadatos — etapa201

`driver_boot_ipc.hpp` y `BootIPC.swift` definen136 bytes canónicos para la vinculación
registro/época/instancia/nonce/contador, con campos futuros de lease. Cinco vectores
independientes contrastan C++ y Swift. `ArcherControlClient` solo ofrece hello y
consulta de identidad; no son informes de conectividad. No admite memoria compartida,
llamadas async, registros, TX, arranque ni commit. Ambos tipos de cola usan Default
del proveedor. Los controles internos siguen siendo LOCALONLY.

La identidad se consulta con CopyClientEntitlements del task propietario. La política
compilada exige Team/App ID exactos y userclient-access para el driver. Está vacía,
por lo que toda conexión se deniega; no hay bypass ni cambios de seguridad del Mac.
La propiedad IOServiceDEXTEntitlements exige permisos del proceso DEXT, mientras
la autorización del cliente se comprueba aparte. No se asume que el App ID prefix
sea el Team ID. Nonce y checksum no reemplazan la autenticación del transporte.

```sh
sh driverkit/test_ipc.sh
sh driverkit/build.sh
python3 driverkit/verify_bundle.py
bash desktop/build.sh
```

ASan/UBSan:136 truncamientos,10000 mutaciones (2803 formatos válidos/7197 rechazados),
replay/identidad/nonce/contador y política por defecto. Swift:160 comprobaciones;
almacén:105 y app:31. DEXT y app compilan ARM/Intel, sin instalar la extensión.
Faltan conexión firmada real, adaptador IOConnect, comandos de lease/commit ligados
al almacén/coordinador y recuperación DIRTY. Nada de esto se llama desde la UI.
Evidencia: [etapa201](../research/driverkit-stage201-observation.json).

## Adaptador IOConnect anfitrión — etapa202

`BootMetadataConnection.swift` implementa conexión tipo1, hello y consulta de
identidad, con retención/cierre de derechos y sin reintentos. Comprueba el servicio,
su proveedor USB y un CDHash compilado antes/después de abrir y consultar. Los pins
están vacíos, por lo que no se llama a IOKit en el flujo predeterminado. Deben proceder
de una versión firmada validada, nunca de la propiedad que se está comprobando.
Falta contrastar esa propiedad y la conexión real con la extensión instalada.

El almacén persiste el nonce dentro de DIRTY y emite una sola admisión en memoria
para el lease activo. `BootPreparedRequest` exige el mismo hello/binding/nonce,
incorpora UUID/generación/hash y consume esa admisión al construir el sobre. El
adaptador actual no permite enviarlo; los selectores de arranque/commit no existen.
Registros antiguos sin nonce siguen legibles, pero no pueden emitir admisiones IPC.

```sh
bash desktop/test_connection.sh
bash desktop/test_session_store.sh
sh driverkit/test_ipc.sh
bash desktop/test.sh
bash desktop/build.sh
```

91 comprobaciones nuevas,105 de almacén,160 de codec Swift y31 de app pasan, junto
con C++/ASan/UBSan. App compilada ARM/Intel con firma local. IOKit se simuló; no se
abrió ni se instaló un controlador. No hay llamada desde la UI. El adaptador es
síncrono y aún no tiene deadline cancelable del lado anfitrión. Falta el canal de
comandos de lease/commit con el coordinador y la recuperación fría DIRTY.
Evidencia: [etapa202](../research/driverkit-stage202-observation.json).

## Propietario y commit del controlador — etapa203

`DriverBootOwner` vincula un único lease a binding/nonce/UUID/generación/digest y
bloquea reclamación o commit repetidos. El coordinador produce hechos de frontera
solo en await_commit: descarga, controles verificados, drenaje y ventanas restauradas.
El reporte192 (tag6) los vincula al lease. Commit exige ese reporte, generación+1,
un digest CLEAN nuevo y frontera real todavía válida. Un hash representa la
persistencia declarada por la app autorizada; no es una firma ni acceso a disco
por parte de DriverKit. La ruta de bootstrap no envía H2C.

Los selectores2 prepare/3 query/4 commit/5 cancel están implementados, pero bloqueados
por `archer_boot_commands_enabled=false` tanto en el UserClient como en el puente.
Team/App ID y pins continúan sin configurar. El adaptador202 sigue siendo de solo
metadatos. No hay llamada desde la UI ni arranque desde Start. Un ACK de prepare o
cancel no significa restauración ni CLEAN. Cerrar la conexión cancela su propietario;
otra conexión no puede apropiárselo. Los helpers de registros/bulk excluyen I/O
ordinario mientras el lease esté reclamado, incluso después de fallo o commit,
hasta un futuro traspaso autorizado al controlador de radio/red.

```sh
sh driverkit/test_owner.sh
sh driverkit/test_boot_sequence.sh
sh driverkit/test_rx_drain.sh
sh driverkit/test_dispatcher.sh
sh driverkit/build.sh
python3 driverkit/verify_bundle.py
bash desktop/build.sh
```

218 pruebas Swift y simulación cruzada: DIRTY con fsync → C++ bootstrap simulado →
reporte192 → CLEAN con fsync → commit C++ único. Fixture independiente, truncamientos,
nonce/lease/época ajenos y controles de fase/replay pasan con ASan/UBSan en C++.
También pasan las regresiones y compilación ARM/Intel. No hubo UserClient instalado,
IOConnect real, USB ni transmisión. Faltan adaptador anfitrión de control con plazos,
conexión firmada, recuperación DIRTY y activación revisada antes de probar por hardware.
Evidencia: [etapa203](../research/driverkit-stage203-observation.json).

## Flujo anfitrión y worker con plazos — etapa204

`BootControlConnection` implementa prepare tras DIRTY durable, consultas136/192 y
commit tras CLEAN durable, con ACK exacto, identidad estable y ningún reenvío de OUT.
Un fallo desde que comienza a persistirse CLEAN se conserva como commitUncertain;
no se deshace el registro ni se adopta un lease después de reiniciar. Cancel ACK no
significa restauración. La sesión exitosa conserva conexión y lock para un futuro
traspaso explícito a radio/red y se cierra asíncronamente.

`BootControlRunner` mantiene una operación por instancia. Timeout/cancelación se
publican sin liberar un RPC, cierre o fsync que siga pendiente; el worker conserva
los recursos hasta su retorno. Las respuestas tardías no avanzan el protocolo ni
cambian el resultado ya publicado. Las consultas pendientes usan nuevos contadores
y espera interrumpible, sin repetir prepare/commit. El cierre tardío conserva su
error y nunca vuelve a consumir el mismo derecho de conexión.

```sh
bash desktop/test_control.sh
bash desktop/test_connection.sh
bash desktop/test_session_store.sh
sh driverkit/test_owner.sh
bash desktop/build.sh
```

90 comprobaciones nuevas, relojes deterministas, timer real e integración con el
núcleo C++ simulado pasan; también las regresiones y la compilación ARM/Intel.
No se probó Kernel/UserClient real. BootControlPolicy y disponibilidad del backend
siguen deshabilitadas, sin pins de control; el gate nativo203 también sigue false.
No hay llamada desde la UI, arranque real ni interfaz Ethernet. Faltan recuperación
DIRTY, suspensión/terminación y validación con una versión firmada antes de activar.
Evidencia: [etapa204](../research/driverkit-stage204-observation.json).
