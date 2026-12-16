import copy
import datetime as dt
import hashlib
import importlib.util
from pathlib import Path
import tempfile
import unittest
import plistlib
from types import SimpleNamespace
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('driver_package', Path(__file__).parents[1] / 'tools/package_driver_app.py')
package = importlib.util.module_from_spec(spec)
spec.loader.exec_module(package)


class DriverPackageTest(unittest.TestCase):
    cert = b'public test certificate, not a signing key'
    team = 'ABCDE12345'

    def profile(self, driver=False):
        identifier = package.DRIVER_ID if driver else package.HOST_ID
        entitlements = {'com.apple.application-identifier': 'PREFIX1234.' + identifier,
                        'com.apple.developer.team-identifier': self.team}
        if driver:
            entitlements.update({'com.apple.developer.driverkit': True,
                                 'com.apple.developer.driverkit.family.networking': True,
                                 package.USB: [{'idVendor': 0x37ad}]})
        else:
            entitlements.update({package.INSTALL: True, package.ACCESS: ['*']})
        return {'ExpirationDate': dt.datetime.now(dt.timezone.utc) + dt.timedelta(hours=1),
                'TeamIdentifier': [self.team], 'ApplicationIdentifierPrefix': ['PREFIX1234'],
                'DeveloperCertificates': [self.cert], 'Entitlements': entitlements}

    @property
    def identity(self):
        return hashlib.sha1(self.cert).hexdigest()

    def test_narrow_code_permissions_from_broad_profile_grants(self):
        team, host = package.validate_profile(self.profile(), package.HOST_ID, self.identity)
        self.assertEqual(team, self.team)
        self.assertEqual(host[package.ACCESS], [package.DRIVER_ID])
        self.assertEqual(host['com.apple.application-identifier'], 'PREFIX1234.' + package.HOST_ID)
        _, driver = package.validate_profile(self.profile(True), package.DRIVER_ID, self.identity)
        self.assertEqual(driver[package.USB], [{'idVendor': 0x37ad, 'idProduct': 0x0104}])
        self.assertNotIn('com.apple.developer.driverkit.allow-any-userclient-access', driver)

    def test_profile_rejections(self):
        for mode in range(8):
            p = copy.deepcopy(self.profile(True))
            if mode == 0: p['ExpirationDate'] = dt.datetime(2000, 1, 1)
            if mode == 1: p['DeveloperCertificates'] = [b'wrong']
            if mode == 2: p['TeamIdentifier'] = ['bad']
            if mode == 3: p['Entitlements']['com.apple.developer.driverkit.family.networking'] = False
            if mode == 4: p['Entitlements'][package.USB] = [{'idVendor': 0x37ad, 'idProduct': 999}]
            if mode == 5: p['Entitlements']['com.apple.application-identifier'] = self.team + '.*'
            if mode == 6: p['Entitlements']['com.apple.developer.team-identifier'] = 'OTHER12345'
            if mode == 7: p['Entitlements'][package.USB] = True
            with self.subTest(mode=mode), self.assertRaises(ValueError):
                package.validate_profile(p, package.DRIVER_ID, self.identity)

    def test_missing_profile_fails_before_staging_or_signing(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'never-created'
            args = SimpleNamespace(identity=self.identity, host_profile=str(Path(directory)/'missing'),
                                   driver_profile='missing', output=str(output))
            with patch.object(package, 'run') as signer:
                with self.assertRaises(OSError): package.package(args)
                signer.assert_not_called()
                self.assertFalse(output.exists())

    def test_profile_symlink_rejected_before_cms(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / 'target'; target.write_bytes(b'test')
            alias = Path(directory) / 'alias'; alias.symlink_to(target)
            with patch.object(package.subprocess, 'run') as cms:
                with self.assertRaises(OSError): package.profile(alias)
                cms.assert_not_called()

    def test_staging_signs_inner_first_and_preserves_sources(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            app, driver, output = root/'Base.app', root/'Base.dext', root/'signed'
            for path, identifier, kind in [(app, package.HOST_ID, 'APPL'), (driver, package.DRIVER_ID, 'DEXT')]:
                (path/'Contents').mkdir(parents=True)
                (path/'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': identifier, 'CFBundlePackageType': kind, 'OSBundleUsageDescription': 'Archer USB'}))
            original = (app/'Contents/Info.plist').read_bytes()
            args = SimpleNamespace(identity=self.identity, host_profile='host', driver_profile='driver', output=str(output), app=str(app), dext=str(driver))
            commands = []
            with patch.object(package, 'profile', side_effect=[(b'host frozen', self.profile()), (b'driver frozen', self.profile(True))]), patch.object(package, 'run', side_effect=commands.append), patch.object(package.subprocess, 'run', return_value=SimpleNamespace(stderr='TeamIdentifier='+self.team+'\n')):
                package.package(args)
            staged = output/'Archer Control.app'
            self.assertEqual((staged/'Contents/embedded.provisionprofile').read_bytes(), b'host frozen')
            self.assertEqual((staged/'Contents/Library/SystemExtensions/ArcherUSB.dext/Contents/embedded.provisionprofile').read_bytes(), b'driver frozen')
            self.assertEqual([Path(c[-1]).name for c in commands if '--sign' in c], ['ArcherUSB.dext', 'Archer Control.app'])
            self.assertTrue((output/'package.json').exists())
            self.assertEqual((app/'Contents/Info.plist').read_bytes(), original)
            self.assertFalse((app/'Contents/Library').exists())
            with patch.object(package, 'profile', side_effect=[(b'host', self.profile()), (b'driver', self.profile(True))]), patch.object(package, 'run') as signer:
                with self.assertRaises(ValueError): package.package(args)
                signer.assert_not_called()


if __name__ == '__main__':
    unittest.main()
