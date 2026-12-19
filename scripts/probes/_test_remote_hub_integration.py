"""Validate the vendored Android bundle, a packed bundle directory, or an APK."""
import hashlib
import io
import json
from pathlib import Path
import sys
import tarfile
import zipfile

root = Path(__file__).resolve().parents[2]
if len(sys.argv) == 2 and not Path(sys.argv[1]).is_dir():
    apk = zipfile.ZipFile(sys.argv[1])
    assets = zipfile.Path(apk, 'assets/')
    bundle = assets / 'remote-hub'
else:
    assets = root / 'app/src/main/assets'
    bundle = Path(sys.argv[1]) if len(sys.argv) == 2 else root / 'vendor/remote-hub'

meta = json.loads((bundle / 'bundle.json').read_bytes())
data = (bundle / meta['tgz']).read_bytes()
assert hashlib.sha256(data).hexdigest() == meta['sha256']
with tarfile.open(fileobj=io.BytesIO(data)) as tar:
    def text(name):
        return tar.extractfile('package/' + name).read().decode()
    pkg = json.loads(text('package.json'))
    assert pkg['name'] == meta['pkg'] == '@xiaopb/dsh-remote-hub'
    assert pkg['version'] == meta['version'] == '0.5.5'
    assert not pkg.get('dependencies')
    assert text('LICENSE') and text('lib/auth.js') and text('lib/index.js')
    patch = text(pkg['dsh']['bundle']['patch'].removeprefix('./'))
    assert '- id: remote-hub\n' in patch and '- id: remote-hub-auth\n' in patch
    assert 'accountAuth:\n          enabled: true' in patch
    client = text('lib/client.js')
    assert 'remote-hub-account' in client and 'dsh-app://remote-settings' in client
    assert 'DshAndroidBack' in client
    assert 'state.guard?.network === "lan" && state.lanCandidates' in client
    assert 'state.guard?.network === "lan" && state.listenAddress' in client
    assert '"cfg-public-authorities"' in client, 'Missing public domain input in the devices panel'
    for token in (
        '--rh-blue: #3E5F90;', '--rh-blue-text: #3E5F90;', '--rh-blue-text: #A7C8FF;',
        '--rh-blue-bg: rgba(62,95,144,.1);', '--rh-blue-bg: rgba(167,200,255,.15);',
        '--rh-blue-ring: rgba(62,95,144,.24);', '--rh-fs-h1: 20px;', '--rh-fs-h2: 16px;',
        '--rh-fs-body: 14px;', '--rh-radius: 16px;', '--rh-radius-sm: 12px;',
        'height: 40px; padding: 8px 16px;',
    ):
        assert token in client, f'Missing Web Hub style: {token}'
    assert meta['tgz'] == 'xiaopb-dsh-remote-hub-0.5.5-android.5.tgz'
    assert '.rh-dialog-scrim.is-closing' in client and 'backdrop-filter: blur(8px)' in client
    assert '@keyframes rh-scrim-out' in client and '@keyframes rh-dialog-out' in client
    dialog = client.split('function DeviceDeleteDialog(props) {')[1].split('// .build/')[0]
    for marker in ('rh-dialog-scrim is-closing', 'rh-card rh-dialog-panel', 'rh-dialog-title',
                   'device-delete-confirm', 'aria-describedby', 'prefers-reduced-motion: reduce',
                   'clearTimeout', 'Escape', 'Tab'):
        assert marker in dialog, f'Missing device deletion UI: {marker}'
    assert 'blur(2px)' not in dialog and '480px' not in dialog
    assert 'publicAuthorities: [...config.publicAuthorities]' in text('lib/index.js')
    host = text('lib/index.js')
    devices = host.split('assertOwnerCaller(this.ctx, "hub/admin.devices");')[1].split('devices: this.deps.devices')[0]
    assert 'get guard() { return deps.guard(); }' in host
    assert 'network: this.deps.guard.network' in devices and 'loopbackOrigin: this.deps.guard.loopbackOrigin' in devices
adapter = assets / 'android-plugins/remote-hub-settings'
assert (adapter / 'index.js').is_file()
assert '__dshOpenRemoteHub' in (adapter / 'client.js').read_bytes().decode()
print('Remote Hub', meta['tgz'], 'OK: checksum, modules, account authentication, public domains, Android navigation, theme, delete dialog')
