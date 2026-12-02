#!/usr/bin/env python3
"""Build and run a disposable Mac app using only the production transport and a synthetic fixture."""
import argparse
from datetime import datetime
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile


TEAM = '3TUERHN53E'
BUNDLE = 'com.o1xhack.codexbar'
TEST_BUNDLE = 'com.o1xhack.codexbar.productivitytest'
IDENTITY = f'Developer ID Application: Yuxiao Wang ({TEAM})'
CLOUD = 'com.apple.developer.icloud-'
CONTAINERS = ['iCloud.com.o1xhack.codexbar', 'iCloud.com.o1xhack.productivity']
KVS = 'com.apple.developer.ubiquity-kvstore-identifier'
ENTS = {
    'com.apple.application-identifier': f'{TEAM}.{BUNDLE}',
    'com.apple.developer.team-identifier': TEAM,
    'com.apple.security.application-groups': [f'{TEAM}.com.steipete.codexbar'],
    KVS: f'{TEAM}.com.codexbar.shared',
    CLOUD + 'services': ['CloudKit'], CLOUD + 'container-identifiers': CONTAINERS,
    CLOUD + 'container-environment': 'Production',
}


def expected_entitlements(productivitytest):
    if not productivitytest:
        return ENTS
    return {
        'com.apple.application-identifier': f'{TEAM}.{TEST_BUNDLE}',
        'com.apple.developer.team-identifier': TEAM,
        CLOUD + 'services': ['CloudKit'], CLOUD + 'container-identifiers': [CONTAINERS[1]],
        CLOUD + 'container-environment': 'Production',
    }


def check_profile(p, productivitytest):
    expected = expected_entitlements(productivitytest)
    e = p['Entitlements']
    services = e.get(CLOUD + 'services')
    env = e.get(CLOUD + 'container-environment')
    containers = e.get(CLOUD + 'container-identifiers')
    if productivitytest:
        # Some Apple profiles include generic team-wide KVS authorization. Never
        # request KVS in the signed probe, and reject explicit legacy grants.
        scoped = (containers == expected[CLOUD + 'container-identifiers']
                  and e.get(KVS) in (None, TEAM + '.*') and not e.get('com.apple.security.application-groups')
                  and e.get('com.apple.developer.ubiquity-container-identifiers', []) in ([], [CONTAINERS[1]]))
    else:
        scoped = isinstance(containers, list) and set(CONTAINERS) <= set(containers) and e.get(KVS) in (ENTS[KVS], TEAM + '.*')
    if not (p.get('TeamIdentifier') == [TEAM] and 'OSX' in p.get('Platform', [])
            and p.get('ProvisionsAllDevices') is True and p['ExpirationDate'] > datetime.utcnow()
            and e.get('com.apple.application-identifier') == expected['com.apple.application-identifier']
            and e.get('com.apple.developer.team-identifier') == TEAM
            and scoped and p.get('DeveloperCertificates')
            and (services == '*' or isinstance(services, list) and 'CloudKit' in services)
            and (env == 'Production' or isinstance(env, list) and 'Production' in env)):
        raise SystemExit('Refusing profile: incompatible Mac App ID, team, Production scope or Developer ID profile.')
    return p['DeveloperCertificates']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--productivitytest', action='store_true', help='isolated test App ID; not final candidate proof')
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--dry-run', action='store_true', help='compile and test the in-memory fixture only')
    mode.add_argument('--run', metavar='NEW_RECEIPT', type=Path, help='one synthetic Production write/read/delete')
    mode.add_argument('--cleanup', metavar='EXISTING_RECEIPT', type=Path, help='recover only the receipt fixture')
    args = parser.parse_args()
    bundle = TEST_BUNDLE if args.productivitytest else BUNDLE
    expected = expected_entitlements(args.productivitytest)
    os.umask(0o077)
    here = Path(__file__).resolve().parent
    sync = here.parents[1] / 'Sources/CodexBarCore/Sync'
    with tempfile.TemporaryDirectory(prefix='productivity-probe-') as temp:
        root = Path(temp)
        app = root / 'ProductivityAcceptance.app'
        contents = app / 'Contents'
        executable = contents / 'MacOS/ProductivityAcceptance'
        executable.parent.mkdir(parents=True)
        (contents / 'Info.plist').write_bytes(plistlib.dumps({
            'CFBundleIdentifier': bundle, 'CFBundleExecutable': executable.name,
            'CFBundleName': 'ProductivityAcceptance', 'CFBundlePackageType': 'APPL',
            'CFBundleVersion': '1', 'CFBundleShortVersionString': '1.0', 'LSUIElement': True,
        }))
        if not args.dry_run:
            receipt = (args.run or args.cleanup).absolute()
            if receipt.is_symlink() or (args.run and os.path.lexists(receipt)) or (args.cleanup and not receipt.is_file()):
                parser.error('--run needs a new receipt path; --cleanup needs the original regular receipt')
            variable = 'CODEXBAR_PRODUCTIVITY_TEST_PROFILE' if args.productivitytest else 'CODEXBAR_PRODUCTIVITY_PROFILE'
            profile = os.environ.get(variable)
            if not profile or not Path(profile).is_file():
                parser.error(f'set {variable} to the Developer ID profile for {bundle}')
            embedded = contents / 'embedded.provisionprofile'
            shutil.copyfile(profile, embedded)
            certs = check_profile(plistlib.loads(subprocess.check_output(['security', 'cms', '-D', '-i', embedded])), args.productivitytest)
        flags = ['-D', 'PRODUCTIVITY_TEST_PROBE'] if args.productivitytest else []
        subprocess.run(['xcrun', 'swiftc', *flags, '-parse-as-library', here / 'ProductivityAcceptance.swift',
                        sync / 'ProductivityFact.swift', sync / 'ProductivityOutbox.swift',
                        sync / 'ProductivityCloudTransport.swift', '-o', executable], check=True)
        if args.dry_run:
            subprocess.run([executable, '--dry-run'], check=True)
            return
        entitlements = root / 'entitlements.plist'
        entitlements.write_bytes(plistlib.dumps(expected))
        subprocess.run(['codesign', '--force', '--timestamp=none', '--options', 'runtime', '--sign', IDENTITY,
                        '--entitlements', entitlements, app], check=True)
        requirement = (f'identifier "{bundle}" and anchor apple generic and certificate leaf[subject.OU] = "{TEAM}" '
                       'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists')
        subprocess.run(['codesign', '--verify', '--strict', '-R=' + requirement, app], check=True)
        actual = subprocess.check_output(['codesign', '-d', '--entitlements', '-', '--xml', app])
        if plistlib.loads(actual) != expected:
            raise SystemExit(f'Refusing to launch: signed entitlements differ from the Production contract for {bundle}.')
        subprocess.run(['codesign', '-d', f'--extract-certificates={root}/cert', app], check=True)
        if (root / 'cert0').read_bytes() not in certs:
            raise SystemExit('Refusing to launch: embedded profile does not authorize this leaf certificate.')
        subprocess.run([executable, '--run' if args.run else '--cleanup', receipt], check=True)


if __name__ == '__main__':
    main()
