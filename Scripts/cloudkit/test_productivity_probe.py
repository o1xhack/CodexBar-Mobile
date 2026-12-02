"""Synthetic guard tests; no credentials, Apple tooling, signing or network."""
import copy
from datetime import datetime, timedelta
import unittest

import productivity_probe as probe


def fixture(isolated):
    return {'TeamIdentifier': [probe.TEAM], 'Platform': ['OSX'], 'ProvisionsAllDevices': True,
            'ExpirationDate': datetime.utcnow() + timedelta(days=1), 'DeveloperCertificates': [b'fixture'],
            'Entitlements': copy.deepcopy(probe.expected_entitlements(isolated))}


class ScopeTests(unittest.TestCase):
    def test_exact_signed_test_entitlements(self):
        self.assertEqual(probe.expected_entitlements(True), {
            'com.apple.application-identifier': '3TUERHN53E.com.o1xhack.codexbar.productivitytest',
            'com.apple.developer.team-identifier': '3TUERHN53E',
            'com.apple.developer.icloud-container-identifiers': ['iCloud.com.o1xhack.productivity'],
            'com.apple.developer.icloud-services': ['CloudKit'],
            'com.apple.developer.icloud-container-environment': 'Production',
        })

    def test_profiles_are_not_interchangeable(self):
        for isolated in [True, False]:
            self.assertEqual(probe.check_profile(fixture(isolated), isolated), [b'fixture'])
            with self.assertRaises(SystemExit):
                probe.check_profile(fixture(not isolated), isolated)

    def test_rejects_excess_or_wrong_test_grants(self):
        for key, value in [
                (probe.CLOUD + 'container-identifiers', probe.CONTAINERS),
                (probe.CLOUD + 'container-identifiers', ['*']),
                (probe.CLOUD + 'container-identifiers', []),
                (probe.CLOUD + 'container-environment', 'Development'),
                ('com.apple.application-identifier', '3TUERHN53E.com.o1xhack.codexbar'),
                ('com.apple.developer.ubiquity-container-identifiers', [probe.CONTAINERS[0]]),
                ('com.apple.security.application-groups', ['3TUERHN53E.com.steipete.codexbar']),
                (probe.KVS, '3TUERHN53E.com.codexbar.shared')]:
            with self.subTest(key=key, value=value), self.assertRaises(SystemExit):
                p = fixture(True)
                p['Entitlements'][key] = value
                probe.check_profile(p, True)

    def test_generic_profile_kvs_is_never_requested(self):
        p = fixture(True)
        p['Entitlements'][probe.KVS] = '3TUERHN53E.*'
        self.assertEqual(probe.check_profile(p, True), [b'fixture'])
        self.assertNotIn(probe.KVS, probe.expected_entitlements(True))


if __name__ == '__main__':
    unittest.main()
