# Etapa217 — revisión de perfiles disponibles

Fecha: 2026-12-17. Se revisaron de nuevo las dos ubicaciones estándar de perfiles.
MobileDevice/Provisioning Profiles no existe. Xcode/UserData/Provisioning Profiles
contiene ahora dos perfiles; se decodificaron en una consulta de lectura fuera del
sandbox, porque security cms no pudo decodificarlos dentro de este.

Ambos perfiles corresponden a otra aplicación y a plataformas iOS/xrOS/visionOS.
Ninguno concede DriverKit ni system-extension.install. No son perfiles macOS para
local.archer.control y local.archer.control.driver; no se usaron para firmar.
No se copiaron sus contenidos, nombres de aplicaciones ni información personal
a este informe.

La disponibilidad de perfiles nuevos no elimina el bloqueo de instalación de216.
No hubo firma, activación, instalación, tráfico USB, cambios de seguridad ni pruebas
físicas. Sigue siendo necesario aportar los perfiles compatibles descritos en
[INSTALLATION.md](../driverkit/INSTALLATION.md). No se vuelve a ejecutar ningún
ensayo histórico.
