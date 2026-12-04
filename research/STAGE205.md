# Etapa205 — diagnóstico del registro antes de recuperar

Fecha:2026-12-03. Se añadió `BootSessionStore.snapshot()` como consulta bajo el
mismo mutex, lock de archivo y controles de integridad que prepare/commit.
Expone fase, generación, binding, cantidades del ledger, hash del registro exacto
y existencia de un lease activo en esta instancia. No expone nonce ni crea una
admisión. Un almacén vacío informa cero capacidad, sin inventar un lease CLEAN.

`cleanRecorded` significa únicamente CLEAN persistido en el anfitrión. No prueba
que el controlador recibiera commit: esa incertidumbre puede sobrevivir a un
reinicio. DIRTY reabierto tampoco se adopta como lease activo. La consulta rechaza
un lock sustituido o un registro modificado; la instancia queda envenenada incluso
si después se restituyen los bytes originales. No se añade ninguna escritura,
borrado, desbloqueo o forma de saltar la recuperación física.

Validación:117 comprobaciones del almacén (12 nuevas), incluidas conservación de
bytes, hash exacto, reinicio, conteos y sustitución de archivos. Las90 pruebas del
runner/control también pasan. Pruebas con directorios temporales; sin IOKit real,
USB ni TX. No se recompiló el bundle de escritorio ni el DEXT en esta etapa.

Pendiente: producir evidencia autenticada de ausencia y nueva sesión física,
verificar un perfil frío mediante el controlador y definir la transición durable
que archive DIRTY sin reutilizar su lease. Cambiar el identificador USB o declarar
manualmente una reconexión no constituye por sí mismo esa prueba. La consulta es
una base de diagnóstico, no una recuperación terminada. La UI todavía no la usa;
todos los gates de control permanecen deshabilitados. Investigación:66/100.
