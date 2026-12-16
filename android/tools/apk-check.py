"""Boundary checks on the built cashier APK: exact permissions and the manifest's security flags.

python3 android/tools/apk-check.py <app-debug.apk>
"""
import os, pathlib, re, subprocess, sys

apk = sys.argv[1]
sdk = os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT')
if not sdk:
    props = pathlib.Path(__file__).resolve().parents[1] / 'local.properties'
    sdk = next((l.split('=', 1)[1].strip() for l in props.read_text().splitlines() if l.startswith('sdk.dir=')), None) if props.exists() else None
assert sdk, 'ANDROID_HOME or sdk.dir is required'
aapt2 = pathlib.Path(sdk) / 'build-tools' / '35.0.0' / 'aapt2'
perms = subprocess.run([str(aapt2), 'dump', 'permissions', apk], capture_output=True, text=True, check=True).stdout
found = sorted(re.findall(r"uses-permission: name='([^']+)'(?: maxSdkVersion='(\d+)')?", perms))
expected = sorted([
    ('android.permission.BLUETOOTH', '30'),
    ('android.permission.BLUETOOTH_ADMIN', '30'),
    ('android.permission.BLUETOOTH_CONNECT', ''),
    ('android.permission.INTERNET', ''),
])
assert found == expected, 'unexpected permissions: ' + repr(found)
xml = subprocess.run([str(aapt2), 'dump', 'xmltree', '--file', 'AndroidManifest.xml', apk], capture_output=True, text=True, check=True).stdout
def flag(name):
    m = re.search(r'A: http://schemas.android.com/apk/res/android:' + name + r'\(0x[0-9a-f]+\)=(\w+)', xml)
    return m and m.group(1)
assert flag('usesCleartextTraffic') == 'false', 'cleartext traffic must be off'
assert flag('allowBackup') == 'false', 'backup must be off'
assert xml.count('E: activity ') == 1, 'exactly one activity'
assert xml.count('E: service ') == 0 and xml.count('E: receiver ') == 0 and xml.count('E: provider ') == 0, 'no services, receivers or providers'
assert 'android.permission.ACCESS_FINE_LOCATION' not in perms and 'BLUETOOTH_SCAN' not in perms
print('PASS APK boundary: 4 expected permissions only (no scan, no location), cleartext off, backup off, one activity, no services/receivers/providers')
