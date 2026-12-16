# Empaquetado y activación del controlador

El activador está en Archer Control → View → Controlador USB…. El build de desarrollo
actual no contiene un DEXT firmado y bloquea la activación. Esta etapa no instala
una extensión ni habilita los gates de arranque del backend.

## Recursos pendientes

Se necesitan perfiles macOS vigentes para `local.archer.control` y
`local.archer.control.driver`, del mismo equipo, que incluyan el certificado de
firma elegido. El host necesita system-extension.install y userclient-access para
el driver. El DEXT necesita DriverKit, family.networking y transport.usb para
37ad:0104. La membresía por sí sola no garantiza la concesión de estas capacidades.

Referencias: [perfiles DriverKit](https://developer.apple.com/help/account/provisioning-profiles/create-a-driverkit-development-provisioning-profile)
y [solicitud de capacidades](https://developer.apple.com/documentation/driverkit/requesting-entitlements-for-driverkit-development).

## Preparar una copia firmada

Con los builds base actualizados y los recursos anteriores disponibles:

```sh
python3 tools/package_driver_app.py \
  --identity CERTIFICATE_SHA1_40_HEX \
  --host-profile /ruta/host.provisionprofile \
  --driver-profile /ruta/driver.provisionprofile \
  --output artifacts/driver-signed-staging-NUEVO
```

Sustituir los placeholders por rutas y certificado reales. La salida debe ser
nueva. No se sobrescribe el build original. El script comprueba IDs, equipo,
vigencia, certificado y alcance de perfiles; incorpora copias inmutables de estos,
firma primero el DEXT y después el host, y verifica ambas firmas. Los entitlements
codificados limitan USB al producto exacto y UserClient al driver exacto.

El decodificado CMS y las comprobaciones locales no demuestran por sí solos que
Apple autorice la instalación: macOS mantiene la decisión final. La ruta de firma
real aún no se ha probado por falta de perfiles; las pruebas de empaquetado usan
perfiles y firmante simulados.

## Activación posterior

Revisar `package.json` y la copia generada. Colocar esa app firmada directamente
en Aplicaciones; abrir su panel Controlador USB y pulsar Comprobar. Activar vuelve
a comprobar el paquete antes de enviar una única solicitud a SystemExtensions.
El panel distingue aprobación pendiente, reinicio pendiente, finalización y fallo.
Una extensión existente no se reemplaza automáticamente. La aprobación que pida
macOS debe completarla el usuario.

El [flujo de Apple](https://developer.apple.com/documentation/systemextensions/installing-system-extensions-and-drivers)
requiere el DEXT dentro de Contents/Library/SystemExtensions y la app en Aplicaciones.
No se modifica SIP ni se omiten verificaciones del sistema.

La activación no acredita una interfaz de red funcional: siguen pendientes la
configuración revisada de Team/App y pins, la habilitación controlada de gates y
las pruebas físicas de arranque, recuperación y desconexión. No ejecutar ensayos
históricos ni reutilizar sus reservas para esas pruebas.

## Verificación local

```sh
bash desktop/test_installation.sh
python3 -m unittest discover -s tests -p test_driver_package.py
```

Estas pruebas no instalan extensiones ni envían tráfico USB/Wi-Fi.
