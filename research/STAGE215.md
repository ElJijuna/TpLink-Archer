# Etapa215 — comprobación previa de instalación real

Fecha:2026-12-14. Resultado: instalación y pruebas físicas bloqueadas; no se
presentó una solicitud de activación ni se instaló el DEXT.

La consulta dentro del sandbox devolvió cero identidades y error al listar
extensiones. Se contrastó fuera del sandbox: existe una identidad Apple Development
válida y systemextensionsctl informa cero extensiones instaladas. No se exportaron
claves ni se guardó información personal del certificado en este informe.

En las dos rutas estándar de perfiles (MobileDevice y Xcode/UserData) no se
encontraron perfiles provisionprofile/mobileprovision. El DEXT tampoco tiene perfil
embebido y codesign informa que no está firmado. La app tiene firma ad hoc, sin
TeamIdentifier ni entitlements de instalación, y no incorpora la extensión en
Contents/Library/SystemExtensions. La búsqueda del proyecto no encontró un flujo
OSSystemExtensionRequest de instalación ya implementado.

SIP está habilitado y no se modificó. Policy Team/App, pins y gates continúan
deshabilitados. Un certificado Apple Development, por sí solo, no acredita las
capacidades DriverKit concedidas al App ID. Apple requiere App ID con DriverKit
para emitir su perfil de desarrollo:
[perfil DriverKit](https://developer.apple.com/help/account/provisioning-profiles/create-a-driverkit-development-provisioning-profile).
Los permisos solicitados se vinculan al perfil del equipo y el host necesita su
capacidad de instalación:
[entitlements DriverKit](https://developer.apple.com/documentation/driverkit/requesting-entitlements-for-driverkit-development).

Para la ruta normal faltan perfiles compatibles que autoricen driverkit,
family.networking y transport.usb para37ad:0104 en el DEXT, y system-extension.install
y userclient-access para el host correspondiente. Deben comprobarse IDs/equipo,
certificado, vigencia y alcance de esos perfiles antes de firmar. No se asumió
que el identificador mostrado en el nombre del certificado sea el Team ID.

Con esos recursos disponibles habrá que completar el host activador y empaquetado,
firmar los bundles con sus perfiles, activar mediante SystemExtensions y obtener
la aprobación de macOS si la solicita. Después podrán ejecutarse arranque,
recuperación y desconexión reales con nueva evidencia. La integración del worker214
no equivale a ese mecanismo de instalación.

Estado de pruebas solicitadas: arranque real=no ejecutado; recuperación real=no
ejecutada; desconexión real=no ejecutada. No hubo solicitudes USB, TX, expulsión,
reinicio ni cambios en el ledger histórico. Se conserva el build anterior intacto.
Evidencia local: driverkit-installation-stage215-preflight.json.
