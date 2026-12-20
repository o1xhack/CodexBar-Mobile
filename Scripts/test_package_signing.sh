#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PACKAGE_SCRIPT="$ROOT/Scripts/package_app.sh"
RELEASE_SCRIPT="$ROOT/Scripts/sign-and-notarize.sh"
FUNCTIONS_FILE=$(mktemp "${TMPDIR:-/tmp}/codexbar-package-signing-functions.XXXXXX")
trap 'rm -f "$FUNCTIONS_FILE"' EXIT

python3 - "$PACKAGE_SCRIPT" "$FUNCTIONS_FILE" <<'PY'
import sys
from pathlib import Path

script = Path(sys.argv[1]).read_text()
functions = []
for name in (
    'resolve_package_signing_mode',
    'verify_no_quarantine_attribute',
    'verify_packaged_app_integrity',
    'resign',
):
    start = script.index(f'{name}() {{')
    end = script.index('\n}\n', start) + 3
    functions.append(script[start:end])
Path(sys.argv[2]).write_text('\n\n'.join(functions))
PY

source "$FUNCTIONS_FILE"

unset CODEXBAR_SIGNING
SIGNING_MODE=
resolve_package_signing_mode
[[ "$SIGNING_MODE" == "adhoc" ]]

CODEXBAR_SIGNING=identity
resolve_package_signing_mode
[[ "$SIGNING_MODE" == "identity" ]]

CODEXBAR_SIGNING=invalid
if resolve_package_signing_mode 2>/dev/null; then
  echo "Invalid package signing mode unexpectedly succeeded" >&2
  exit 1
fi

grep -Fq 'CODEXBAR_SIGNING=identity ./Scripts/package_app.sh release' "$RELEASE_SCRIPT"
# Public package/artifact resolution must never fall back to an interactive
# macOS Keychain lookup during headless packaging.
grep -Fq -- '-packageAuthorizationProvider netrc' "$PACKAGE_SCRIPT"

TEMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/codexbar-package-signing.XXXXXX")
trap 'rm -f "$FUNCTIONS_FILE"; rm -rf "$TEMP_DIR"' EXIT
APP="$TEMP_DIR/CodexBar.app"
mkdir -p "$APP/Contents/Frameworks/Sparkle.framework"

xattr() {
  if [[ "${MOCK_QUARANTINE:-0}" == "1" ]]; then
    printf '0081;fake;Safari;https://example.invalid\n'
    return 0
  fi
  return 1
}

codesign() {
  return "${MOCK_CODESIGN_STATUS:-0}"
}

verify_packaged_app_integrity "$APP"

export MOCK_QUARANTINE=1
if verify_packaged_app_integrity "$APP" 2>/dev/null; then
  echo "Quarantined app unexpectedly passed integrity verification" >&2
  exit 1
fi
unset MOCK_QUARANTINE

export MOCK_CODESIGN_STATUS=1
if verify_packaged_app_integrity "$APP" 2>/dev/null; then
  echo "App with an invalid signature unexpectedly passed integrity verification" >&2
  exit 1
fi
unset MOCK_CODESIGN_STATUS

# A timestamp outage must retry every target, including calls without extra arguments.
(
  CODESIGN_ARGS=(--force --timestamp --options runtime --sign 'Fictional Developer ID')
  CODESIGN_ARGS_NO_TIMESTAMP=(--force --options runtime --sign 'Fictional Developer ID')
  calls="$TEMP_DIR/resign-calls"
  codesign() {
    printf 'CALL\0' >> "$calls"
    printf '%s\0' "$@" >> "$calls"
    for argument in "$@"; do
      [[ "$argument" != "--timestamp" ]] || return 1
    done
    return 0
  }
  resign "$TEMP_DIR/Fictional Framework"
  resign "$TEMP_DIR/Fictional CLI" --entitlements "$TEMP_DIR/Fictional CLI.entitlements"
  python3 - "$calls" "$TEMP_DIR" <<'PY'
import sys
from pathlib import Path
parts = Path(sys.argv[1]).read_bytes().decode().split('\0')
calls = []
for value in filter(None, parts):
    if value == 'CALL':
        calls.append([])
    else:
        calls[-1].append(value)
assert len(calls) == 4
for index, target in enumerate(['Fictional Framework', 'Fictional CLI']):
    first, retry = calls[index * 2:index * 2 + 2]
    assert Path(first[-1]) == Path(retry[-1]) == Path(sys.argv[2]) / target
    assert '--timestamp' in first and '--timestamp' not in retry
    assert [value for value in first if value != '--timestamp'] == retry
    assert ('--entitlements' in retry) == (index == 1)
print('Timestamp retry preserves target and optional entitlements.')
PY
)

python3 - "$PACKAGE_SCRIPT" <<'PY'
import itertools
import os
import plistlib
import subprocess
import sys
import tempfile
from datetime import datetime
from pathlib import Path

source = Path(sys.argv[1]).read_text()
start = source.index('BUNDLE_ID="com.o1xhack.codexbar"')
end = source.index('BUILD_TIMESTAMP=', start)
generation = source[start:end]
start = source.index('# Embed provisioning profile.')
end = source.index('\nfi', start) + len('\nfi')
embedding = source[start:end]

for configuration, signing, profile_present, allow_lldb in itertools.product(
    ['release', 'debug'], ['identity', 'adhoc'], [False, True], ['0', '1'],
):
    with tempfile.TemporaryDirectory(prefix='codexbar-entitlement-test-') as directory:
        root = Path(directory)
        app = root / 'CodexBar.app'
        (app / 'Contents').mkdir(parents=True)
        profile = root / 'Provisioning/CodexBar_Dev.provisionprofile'
        if profile_present:
            profile.parent.mkdir(parents=True)
            profile.write_text('synthetic fork profile selection marker\n')
        # An upstream profile must never satisfy the fork's provisioning requirement.
        upstream = root / 'Scripts/profiles/CodexBar-DeveloperID.provisionprofile'
        upstream.parent.mkdir(parents=True)
        upstream.write_text('incompatible upstream profile marker\n')
        env = dict(os.environ, ROOT=str(root), APP=str(app), APP_TEAM_ID='3TUERHN53E',
                   CODEXBAR_PRODUCTIVITY_PROFILE='',
                   CONF=configuration, LOWER_CONF=configuration, SIGNING_MODE=signing, ALLOW_LLDB=allow_lldb)
        result = subprocess.run(['bash', '-eu', '-c', generation + '\n' + embedding],
                                env=env, capture_output=True, text=True)
        expected_failure = (allow_lldb == '1' and configuration != 'debug') or (
            configuration == 'release' and signing == 'identity' and not profile_present)
        if expected_failure:
            assert result.returncode != 0, (configuration, signing, profile_present, allow_lldb)
            continue
        assert result.returncode == 0, result.stderr
        app_entitlements = plistlib.loads((root / '.build/entitlements/CodexBar.entitlements').read_bytes())
        widget_entitlements = plistlib.loads((root / '.build/entitlements/CodexBarWidget.entitlements').read_bytes())
        cli_entitlements = plistlib.loads((root / '.build/entitlements/CodexBarCLI.entitlements').read_bytes())
        cloudkit = signing == 'identity'
        if cloudkit:
            assert app_entitlements['com.apple.developer.team-identifier'] == '3TUERHN53E'
            assert app_entitlements['com.apple.developer.icloud-container-environment'] == 'Production'
            assert app_entitlements['com.apple.developer.icloud-container-identifiers'] == ['iCloud.com.o1xhack.codexbar']
            group = '3TUERHN53E.com.steipete.codexbar' + ('.debug' if configuration == 'debug' else '')
            assert app_entitlements['com.apple.security.application-groups'] == [group]
            assert widget_entitlements['com.apple.security.application-groups'] == [group]
            assert cli_entitlements['com.apple.security.application-groups'] == [group]
            assert 'com.apple.developer.icloud-services' not in widget_entitlements
            assert 'com.apple.developer.icloud-services' not in cli_entitlements
        else:
            assert 'com.apple.developer.icloud-services' not in app_entitlements
            assert 'com.apple.security.application-groups' not in cli_entitlements
        assert widget_entitlements['com.apple.security.app-sandbox'] is True
        assert 'com.apple.security.automation.apple-events' not in widget_entitlements
        embedded = app / 'Contents/embedded.provisionprofile'
        assert embedded.exists() == profile_present
        if embedded.exists():
            assert embedded.read_bytes() == profile.read_bytes()
print('16 entitlement/profile configuration cases passed.')

legacy = 'iCloud.com.o1xhack.codexbar'
productivity = 'iCloud.com.o1xhack.productivity'
start = source.index('sign_main_app() {')
sign_main_app = source[start:source.index('\n}\n', start) + 3]
start = source.index('# Finally sign the app bundle itself')
sign_and_stage = source[start:source.index('\nfi', start) + 3]
for case in ['valid', 'wrong-leaf', 'legacy', 'no-legacy', 'development', 'wrong-app', 'expired', 'adhoc', 'debug']:
    with tempfile.TemporaryDirectory(prefix='codexbar-productivity-signing-') as directory:
        root = Path(directory)
        app = root / 'Test.app'
        (app / 'Contents').mkdir(parents=True)
        profile = root / 'successor.provisionprofile'
        ids = [legacy] if case == 'legacy' else [productivity] if case == 'no-legacy' else [legacy, productivity]
        profile.write_bytes(plistlib.dumps({
            'Platform': ['OSX'], 'ProvisionsAllDevices': True,
            'DeveloperCertificates': [b'retired-test-leaf', b'current-test-leaf'],
            'ExpirationDate': datetime(2000 if case == 'expired' else 2099, 1, 1),
            'Entitlements': {
                'com.apple.application-identifier': '3TUERHN53E.com.o1xhack.codexbar' + ('.mobile' if case == 'wrong-app' else ''),
                'com.apple.developer.team-identifier': '3TUERHN53E',
                'com.apple.developer.ubiquity-kvstore-identifier': '3TUERHN53E.*',
                'com.apple.developer.icloud-services': '*',
                'com.apple.developer.icloud-container-environment': 'Development' if case == 'development' else 'Production',
                'com.apple.developer.icloud-container-identifiers': ids,
            },
        }))
        env = dict(os.environ, ROOT=str(root), APP=str(app), APP_TEAM_ID='3TUERHN53E', ALLOW_LLDB='0',
                   LOWER_CONF='debug' if case == 'debug' else 'release', SIGNING_MODE='adhoc' if case == 'adhoc' else 'identity',
                   CODEXBAR_PRODUCTIVITY_PROFILE=str(profile), STAGED_APP_PATH=str(root / 'stage-marker'),
                   PATH=str(root) + os.pathsep + os.environ['PATH'],
                   TEST_LEAF='unrelated-test-leaf' if case == 'wrong-leaf' else 'current-test-leaf')
        # Stub the OS signing tools; entitlement generation, profile embedding and leaf comparison run unmodified.
        (root / 'security').write_text('#!/bin/bash\n[[ "$1 $2 $3" == "cms -D -i" ]] || exit 1\ncat "$4"\n')
        (root / 'codesign').write_text('''#!/bin/bash
set -eu
case "$1" in
  --force) touch "$ROOT/mock-sealed" ;;
  --verify) [[ -f "$ROOT/mock-sealed" && "$2" == --strict && "$3" == *1.2.840.113635.100.6.1.13* && "$4" == "$APP" ]] ;;
  -d) [[ "$2" == --extract-certificates=* && "$3" == "$APP" ]]; printf %s "$TEST_LEAF" > "${2#*=}0" ;;
  *) exit 1 ;;
esac
''')
        for tool in ['security', 'codesign']:
            (root / tool).chmod(0o700)
        stage_stubs = 'CODESIGN_ARGS=(--force)\ncopy_app_bundle() { touch "$2"; }\nseal_app_bundle_copy() { :; }'
        result = subprocess.run(['bash', '-euo', 'pipefail', '-c', '\n'.join((generation, embedding, sign_main_app,
                                                                             stage_stubs, sign_and_stage))],
                                env=env, capture_output=True, text=True)
        if case == 'wrong-leaf':
            assert result.returncode != 0 and 'does not authorize the signed app leaf' in result.stderr, result.stderr
            assert (root / 'mock-sealed').exists() and not (root / 'stage-marker').exists()
            continue
        if case != 'valid':
            assert result.returncode != 0 and not (app / 'Contents/embedded.provisionprofile').exists(), case
            continue
        assert result.returncode == 0, result.stderr
        assert (root / 'stage-marker').exists()
        assert (app / 'Contents/embedded.provisionprofile').read_bytes() == profile.read_bytes()
        key = 'com.apple.developer.icloud-container-identifiers'
        ents = root / '.build/entitlements'
        assert plistlib.loads((ents / 'CodexBar.entitlements').read_bytes())[key] == [legacy, productivity]
        for name in ['CodexBarWidget', 'CodexBarCLI']:
            assert key not in plistlib.loads((ents / (name + '.entitlements')).read_bytes())
print('9 opt-in Productivity successor profile cases passed (including signed leaf mismatch before staging).')
PY

echo "Package signing tests passed."
