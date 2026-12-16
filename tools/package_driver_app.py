#!/usr/bin/env python3
"""Prepare a separately signed DriverKit host; never activates or installs it."""
import argparse
import datetime as dt
import hashlib
import json
import os
import stat
from pathlib import Path
import plistlib
import re
import shutil
import subprocess

HOST_ID = 'local.archer.control'
DRIVER_ID = HOST_ID + '.driver'
INSTALL = 'com.apple.developer.system-extension.install'
ACCESS = 'com.apple.developer.driverkit.userclient-access'
USB = 'com.apple.developer.driverkit.transport.usb'


def profile(path):
    path = Path(path)
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, 'rb') as stream:
        metadata = os.fstat(stream.fileno())
        if not stat.S_ISREG(metadata.st_mode) or not 0 < metadata.st_size <= 2_097_152:
            raise ValueError('Perfil inválido o demasiado grande')
        raw = stream.read(2_097_153)
    if not 0 < len(raw) <= 2_097_152:
        raise ValueError('Perfil inválido o demasiado grande')
    data = subprocess.run(['/usr/bin/security', 'cms', '-D'], input=raw, check=True, capture_output=True, timeout=20).stdout
    if len(data) > 4_194_304:
        raise ValueError('Contenido CMS demasiado grande')
    return raw, plistlib.loads(data)


def validate_profile(p, bundle_id, identity, now=None):
    now = now or dt.datetime.now(dt.timezone.utc)
    if not isinstance(p, dict):
        raise ValueError('El perfil debe contener un diccionario')
    expiry = p.get('ExpirationDate')
    if not isinstance(expiry, dt.datetime) or expiry.replace(tzinfo=dt.timezone.utc) <= now:
        raise ValueError('Perfil vencido o sin fecha de expiración')
    teams = p.get('TeamIdentifier', [])
    if not isinstance(teams, list) or len(teams) != 1 or not isinstance(teams[0], str) or not re.fullmatch(r'[A-Z0-9]{10}', teams[0]):
        raise ValueError('TeamIdentifier inválido')
    e = p.get('Entitlements', {})
    if not isinstance(e, dict):
        raise ValueError('Entitlements inválidos')
    app_id = e.get('com.apple.application-identifier')
    prefixes = p.get('ApplicationIdentifierPrefix', [])
    if not isinstance(prefixes, list) or not all(isinstance(v, str) for v in prefixes):
        raise ValueError('Prefijos de App ID inválidos')
    if app_id not in [prefix + '.' + bundle_id for prefix in prefixes]:
        raise ValueError('El perfil debe conceder el App ID macOS exacto: ' + bundle_id)
    if not isinstance(p.get('DeveloperCertificates'), list):
        raise ValueError('Faltan certificados del perfil')
    if not any(isinstance(cert, bytes) and hashlib.sha1(cert).hexdigest().upper() == identity.upper() for cert in p.get('DeveloperCertificates', [])):
        raise ValueError('El certificado elegido no pertenece al perfil')
    if e.get('com.apple.developer.team-identifier') != teams[0]:
        raise ValueError('El entitlement de equipo no coincide con el perfil')
    result = {'com.apple.application-identifier': app_id, 'com.apple.developer.team-identifier': teams[0]}
    if bundle_id == DRIVER_ID:
        for key in ['com.apple.developer.driverkit', 'com.apple.developer.driverkit.family.networking']:
            if e.get(key) is not True:
                raise ValueError('Falta capacidad en perfil: ' + key)
            result[key] = True
        if not isinstance(e.get(USB), list):
            raise ValueError('Concesión USB inválida')
        if not any(isinstance(g, dict) and g.get('idVendor') == 0x37ad and g.get('idProduct', 0x0104) == 0x0104 for g in e.get(USB, [])):
            raise ValueError('El perfil no concede USB37ad:0104')
        result[USB] = [{'idVendor': 0x37ad, 'idProduct': 0x0104}]
    else:
        grant = e.get(ACCESS, [])
        if isinstance(grant, str):
            grant = [grant]
        if not isinstance(grant, list):
            raise ValueError('Concesión UserClient inválida')
        if e.get(INSTALL) is not True or not any(v in [DRIVER_ID, '*'] for v in grant):
            raise ValueError('El perfil host necesita instalación y acceso al UserClient')
        result[INSTALL] = True
        result[ACCESS] = [DRIVER_ID]
    return teams[0], result


def run(args):
    subprocess.run(args, check=True, timeout=120)


def package(args):
    if not re.fullmatch(r'[a-fA-F0-9]{40}', args.identity):
        raise ValueError('--identity debe ser el SHA1 de una identidad de firma disponible')
    host_bytes, hp = profile(args.host_profile)
    driver_bytes, dp = profile(args.driver_profile)
    team, host_e = validate_profile(hp, HOST_ID, args.identity)
    driver_team, driver_e = validate_profile(dp, DRIVER_ID, args.identity)
    if team != driver_team:
        raise ValueError('Los perfiles deben pertenecer al mismo equipo')
    app, driver, output = Path(args.app).resolve(), Path(args.dext).resolve(), Path(args.output).resolve()
    if output.exists() or output.is_symlink():
        raise ValueError('La salida ya existe; se conserva sin sobrescribir')
    if any(source == output or source in output.parents for source in [app, driver]):
        raise ValueError('La salida no puede estar dentro de un bundle de origen')
    for path, expected, kind in [(app, HOST_ID, 'APPL'), (driver, DRIVER_ID, 'DEXT')]:
        info = plistlib.loads((path / 'Contents/Info.plist').read_bytes())
        if info.get('CFBundleIdentifier') != expected or info.get('CFBundlePackageType') != kind:
            raise ValueError('Bundle de origen incompatible: ' + expected)
    if not plistlib.loads((driver / 'Contents/Info.plist').read_bytes()).get('OSBundleUsageDescription'):
        raise ValueError('Reconstruye el DEXT con OSBundleUsageDescription')
    output.mkdir(parents=True, mode=0o700)
    staged = output / 'Archer Control.app'
    shutil.copytree(app, staged, symlinks=True)
    embedded = staged / 'Contents/Library/SystemExtensions'
    if embedded.exists():
        raise ValueError('El origen ya incluye extensiones; se requiere build base limpio')
    embedded.mkdir(parents=True)
    dext = embedded / 'ArcherUSB.dext'
    shutil.copytree(driver, dext, symlinks=True)
    for bundle, raw, entitlements, name in [(staged, host_bytes, host_e, 'host'), (dext, driver_bytes, driver_e, 'driver')]:
        (bundle / 'Contents/embedded.provisionprofile').write_bytes(raw)
        (output / (name + '-entitlements.plist')).write_bytes(plistlib.dumps(entitlements))
    # Inner extension first, then its host. No --deep signing or security bypass.
    for bundle, name in [(dext, 'driver'), (staged, 'host')]:
        run(['/usr/bin/codesign', '--force', '--sign', args.identity, '--options', 'runtime', '--entitlements', str(output / (name + '-entitlements.plist')), str(bundle)])
        run(['/usr/bin/codesign', '--verify', '--strict', '--all-architectures', '-R', 'anchor apple generic', str(bundle)])
        info = subprocess.run(['/usr/bin/codesign', '-dvv', str(bundle)], capture_output=True, text=True, check=True).stderr
        if 'TeamIdentifier=' + team not in info.splitlines():
            raise ValueError('La firma no pertenece al equipo del perfil')
    run(['/usr/bin/codesign', '--verify', '--deep', '--strict', str(staged)])
    manifest = {'status': 'signed_staging_not_installed', 'bundle': str(staged), 'team': team, 'activation_submitted': False,
                'profile_sha256': {name: hashlib.sha256(raw).hexdigest() for name, raw in [('host', host_bytes), ('driver', driver_bytes)]}}
    (output / 'package.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print(json.dumps(manifest, indent=2))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--app', default='build/Archer Control.app')
    p.add_argument('--dext', default='build/driverkit/service/ArcherUSB.dext')
    p.add_argument('--identity', required=True)
    p.add_argument('--host-profile', required=True)
    p.add_argument('--driver-profile', required=True)
    p.add_argument('--output', required=True)
    args = p.parse_args()
    try:
        package(args)
    except (ValueError, OSError, subprocess.SubprocessError, plistlib.InvalidFileException) as error:
        p.exit(2, str(error) + '\n')

if __name__ == '__main__':
    main()
