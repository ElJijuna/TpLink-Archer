# Etapa202 — adaptador IOConnect y lease vinculado a la conexión

Fecha:2026-12-02. Resultado: adaptador anfitrión de metadatos implementado, pruebas
con backend IOKit simulado y app compilada ARM/Intel. No hubo conexión real ni cambios
en los comandos admitidos por el controlador.

`BootMetadataConnection` retiene un servicio explícito y comprueba su identidad
antes y después de IOServiceOpen y de cada consulta. Exige clase de servicio de
NetworkingDriverKit, proveedor IOUSBHostInterface, ID de registro estable, IOUserClass
ArcherUSB, nombre del servidor y CDHash de una lista compilada. El ID de interfaz
USB del hello debe coincidir con el proveedor real del servicio. Un cambio o un
error cierra permanentemente el objeto de conexión, sin reapertura ni reenvío.

Los pins deben proceder de artefactos de una versión firmada y previamente validada;
no se derivan del servicio descubierto, del SHA del firmware ni del archivo de
investigación. La lista compilada está vacía: el constructor rechaza antes de hacer
cualquier llamada IOKit. Se exige IOUserServerCDHash en el servicio exacto, con20 bytes
o40 caracteres hexadecimales estrictos. Su presencia/semántica y una conexión con
pins reales todavía requieren contraste físico. La comparación de propiedades en
una simulación no demuestra por sí sola autenticación de una extensión instalada.

`IOKitBootMetadataBackend` implementa IOServiceOpen de tipo1 e IOConnectCallStructMethod
con dos selectores:0 hello y1 consulta de identidad. No reenvía otros selectores ni
inputs que pretendan ser prepare. Buffers de salida de136 bytes, tamaños exactos,
sin descriptores compartidos ni llamadas async. Las consultas se serializan con un
lock. Un error de apertura con un puerto parcial también lo cierra; IOServiceClose
consume el derecho de conexión aun cuando falla su RPC, por lo que no se libera dos
veces. El error de cierre queda disponible al llamador.

El almacén200 añade un nonce de conexión opcional al registro. Es una ampliación
compatible del esquema1: los registros anteriores se leen, pero un lease sin nonce
no puede emitir una admisión IPC. prepare con nonce lo persiste como parte del DIRTY
durable. admission exige el lease activo exacto, la misma vinculación/generación y
el nonce persistido; solo emite una admisión en memoria por lease. Reiniciar no la
restaura. El constructor de esa admisión solo es accesible desde el archivo del
almacén y contiene el SHA256 de los bytes realmente persistidos.

`BootPreparedRequest` verifica el hello, la vinculación y el nonce, codifica el UUID
del lease, generación y digest, y consume la admisión para construir una sola vez
el sobre. Esto no convierte el hash en una firma ni impide que un llamador malicioso
copie bytes: la autorización y el rechazo de replay siguen siendo responsabilidad
del canal/controlador. El adaptador de metadatos no puede enviar ese sobre. Los
comandos prepare/commit/cancel del UserClient siguen sin implementarse ni admitirse.
No se crea ningún lease automáticamente al conectar o al iniciar la app.

Pruebas:91 comprobaciones nuevas con IOKit simulado, incluidas identidad antes/
después de abrir, cambio durante consulta, apertura parcial, retención fallida,
conteo de derechos, cierre con error, tamaño/estado incorrectos, nonce ajeno,
secuencia1/2 y ausencia de reintentos. Se contrasta el digest con el archivo DIRTY,
el orden del UUID y el consumo único de la admisión. Un reinicio conserva DIRTY y
su nonce pero no restaura capacidades. Pasan además105 pruebas del almacén,160 del
codec Swift,31 existentes de app y las pruebas C++ con ASan/UBSan (cinco vectores,
136 truncamientos y10000 mutaciones). App universal y firma local ad hoc verificadas.
El código nativo DriverKit no cambió ni se recompiló en202.

Pendiente: pins de una versión firmada, conexión real, comandos de lease/commit y
reporte de frontera ligados al coordinador, y recuperación fría de DIRTY. El
adaptador es síncrono, sin deadline anfitrión cancelable; no debe ejecutarse desde
la UI principal. Todavía no hay descubrimiento/conexión desde la UI ni una interfaz
Ethernet publicada. También faltan supplicant persistente, colas y pruebas del
sistema. No hubo IOServiceOpen real, transferencias USB, red ni instalaciones; el
ledger de investigación permanece intacto. Progreso de investigación:66/100.

Referencias: [IOKitLib.h de Apple](https://developer.apple.com/documentation/iokit/iokitlib_h),
[implementación IOServiceClose de Apple](https://github.com/apple-oss-distributions/IOKitUser/blob/main/IOKitLib.c)
y [claves IORegistry de XNU](https://github.com/apple-oss-distributions/xnu/blob/main/iokit/IOKit/IOKitKeys.h).
