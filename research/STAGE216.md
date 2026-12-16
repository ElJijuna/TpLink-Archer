# Etapa216 — activador y empaquetado

Fecha: 2026-12-15. Implementación terminada; instalación física pendiente.

Archer Control incorpora View → Controlador USB… con preflight de ubicación,
paquete, identidad, firmas Apple, equipo, perfiles y entitlements. Una acción
explícita repite el preflight antes de solicitar activación. El modelo conserva
el delegado mientras espera aprobación, diferencia reinicio de activación y
rechaza callbacks tardíos. No reemplaza automáticamente una extensión existente.

El empaquetador genera una copia independiente, valida perfiles y certificado,
limita los entitlements codificados, firma DEXT antes del host y verifica firmas.
No instala ni activa. Los perfiles se leen de archivos regulares sin seguir
symlinks y sus bytes se conservan durante todo el empaquetado. La lectura CMS
comprueba consistencia; SystemExtensions sigue siendo la autoridad final.

Validación: 25 comprobaciones Swift de política y ciclo de solicitud; cinco casos
unittest Python de empaquetado, con subcasos de perfiles inválidos. Compilación
ARM64/x86_64 de app y DEXT, verificador del bundle y codesign --verify --deep
--strict del host ad hoc correctos. La firma real con perfiles Apple no se probó;
el test positivo usa un firmante simulado.

QA nativa: el menú abre el panel sin recortes visibles. Detecta app fuera de
Aplicaciones y DEXT embebido ausente; Activar controlador aparece deshabilitado.
La app realizó su refresco pasivo habitual del registro USB. No se presentó
OSSystemExtensionRequest, no hubo instalación, apertura USB nueva desde el
activador, TX ni cambios de seguridad. Los gates de arranque permanecen apagados.
No se ejecutaron pruebas físicas de arranque, recuperación o desconexión.

La auditoría215 no encontró perfiles instalados compatibles. Este trabajo no
compra membresía ni solicita capacidades en nombre del usuario. Continuación:
[guía de instalación](../driverkit/INSTALLATION.md).

Evidencia: artifacts/driverkit-stage216-{installation-tests,package-tests,
desktop-build,dext-build,dext-bundle}.log y manifiesto de hashes
research/driverkit-installation-stage216.json. Los builds archivados sirven para
reproducir esta etapa, sin constituir un paquete listo para instalar.
