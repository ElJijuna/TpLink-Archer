# Etapa201 — protocolo y UserClient de metadatos

Fecha:2026-11-29. Resultado: codec compartido C++/Swift y UserClient DriverKit de
metadatos compilados ARM/Intel. No se estableció una conexión real autenticada ni
se habilitó el arranque USB.

El formato v1 tiene136 bytes, little-endian explícito y sin depender del padding
C++/Swift. Vincula ID de enumeración, época de transporte, instancia del servicio,
nonce de conexión, contador y campos reservados para lease/generación/hash. Rechaza
longitud incorrecta, versión/tipo desconocidos, campos ausentes o incompatibles.
Cinco vectores independientes Python struct.pack contrastan ambos codecs y el orden
UUID. Los tipos prepare/commit/cancel se codifican para el protocolo futuro, pero
no son comandos admitidos por el endpoint nativo actual.

El UserClient solo admite dos selectores: hello y consulta de identidad. La consulta
no es un informe de link, firmware ni conectividad: responde con la vinculación de
la sesión mientras el transporte proveedor sigue disponible. Los contadores deben
ser consecutivos; un mensaje viejo, otra instancia/época/nonce o una conexión cerrada
no puede reiniciar la secuencia. No hay memoria compartida ni llamadas asíncronas,
registros, firmware, TX o comandos de lease/commit expuestos.

La autorización usa CopyClientEntitlements del SDK para consultar los entitlements
del task propietario, no cadenas de identidad enviadas en el mensaje. Exige Team ID,
App ID exactos de la política compilada y userclient-access al bundle del driver;
soporta el valor string o array documentado por Apple. La política está vacía y
rechaza todas las conexiones, tanto en NewUserClient como en Start y ExternalMethod.
No se añadió allow-any-userclient-access ni un bypass booleano de permisos. El
App ID prefix se configura por separado del Team ID; no se supone que sean iguales.

IOServiceDEXTEntitlements en la propiedad de creación exige el entitlement DriverKit
del proceso de la extensión, no sustituye la autorización del task cliente. Ambas
colas del UserClient se asignan a Default del proveedor, evitando DispatchSync entre
colas durante consultas y haciendo seriales consulta/Stop. No se añadió publicación
automática ni BeginBoot. Los UUID/nonces vienen de read_random del SDK; identidad de
registro y época vienen del proveedor. Sus carreras reales todavía no se han medido.

En la app se añade el codec y BootMetadataPeer: una consulta pendiente, verificación
de respuesta exacta y conversión validada al tipo BootDeviceBinding. Todavía no hay
un adaptador IOConnect en la UI ni conexión con BootSessionStore. La política de
identidad, el nonce y SHA256 no constituyen por sí solos una firma de los mensajes;
la autenticación depende del transporte y provisioning de macOS.

Validación host: cinco vectores independientes,136 truncamientos y10000 mutaciones
de payload con encabezado válido (2803 aceptadas por formato y7197 rechazadas).
Todas las aceptadas se recodifican exactamente y pasan por las comprobaciones de
sesión; un formato válido no concede acceso. ASan/UBSan pasan. Swift pasa160
comprobaciones, además de105 del almacén persistente y31 existentes de la app.
La DEXT, ambas clases IIG, el bundle y sus límites LOCALONLY se verifican para ARM/
Intel. La app universal se empaqueta con firma local ad hoc verificada.

No hubo instalación, IOServiceOpen, transferencias USB ni envíos de red. No hay Team/
App ID ni perfiles DriverKit configurados. Falta verificar una conexión firmada real,
implementar el adaptador IOConnect y ligar los comandos del protocolo al propietario,
BootSessionStore y coordinador. También faltan recuperación fría DIRTY, supplicant,
colas Ethernet y pruebas del sistema. El progreso de investigación permanece66/100.

Referencias: API de IOUserClient/IOService del SDK DriverKit27.2 instalado;
[entitlement userclient-access](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.driverkit.userclient-access),
[identificadores de provisioning](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)
y [claves IOKit de XNU](https://github.com/apple-oss-distributions/xnu/blob/main/iokit/IOKit/IOKitKeys.h).
