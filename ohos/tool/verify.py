"""Fail the build on misplaced native assets, a wrong ABI or a stale plugin."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import zipfile

import yaml

root = Path(__file__).resolve().parents[2]
hap, plugins = map(Path, sys.argv[1:])
sdk = Path(os.environ['DEVECO_SDK_HOME']) / 'default/openharmony'
llvm = sdk / 'native/llvm/bin'
version = yaml.safe_load((root / 'pubspec.yaml').read_text())['version']
symbols = {
    'libsbm_ffi.so': 'frb_get_rust_content_hash',
    'libfl_pi_llm.so': 'frb_get_rust_content_hash',
    'libfl_lib_ffi.so': 'frb_get_rust_content_hash',
    'librage_ffi.so': 'rage_generate_x25519',
    'libfl_tty.so': 'pty_create',
    'libsqlite3.so': 'sqlite3_key',
    'libserverbox_tsnet.so': 'sbm_ts_open',
}


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def command(*args):
    return subprocess.check_output(args, text=True)


def dynamic_symbols(path, kind):
    output = command(llvm / 'llvm-nm', '-D', path)
    return {columns[-1] for line in output.splitlines()
            if len(columns := line.split()) >= 2 and columns[-2] in kind}


libc = dynamic_symbols(sdk / 'native/sysroot/usr/lib/aarch64-linux-ohos/libc.so', 'TBDRWV')
with zipfile.ZipFile(hap) as archive, tempfile.TemporaryDirectory() as folder:
    manifest = json.loads(archive.read('module.json'))
    app = manifest['app']
    module = manifest['module']
    check(app['bundleName'] == 'com.errorfg.serverbox', 'Unexpected bundle')
    check(f"{app['versionName']}+{app['versionCode']}" == version, 'Version mismatch')
    check({'phone', 'tablet'} <= set(module['deviceTypes']), 'Missing device type')
    forms = [ext for ext in module.get('extensionAbilities', []) if ext['type'] == 'form']
    check(any(ext['name'] == 'MonitorForm' and any(meta.get('resource') == '$profile:monitor_forms'
              for meta in ext.get('metadata', [])) for ext in forms), 'Missing Monitor form extension')
    cards = json.loads(archive.read('resources/base/profile/monitor_forms.json'))['forms']
    check({card['name'] for card in cards} == {'MonitorStatus', 'MonitorPeak'}, 'Missing Monitor card')
    check(all(card['uiSyntax'] == 'arkts' and set(card['supportDimensions']) == {'2*2', '2*4'}
              for card in cards), 'Missing Monitor card dimensions')
    permissions = {p['name']: p for p in module['requestPermissions']}
    required = {'INTERNET', 'GET_NETWORK_INFO', 'ACCESS_BIOMETRIC', 'VIBRATE', 'READ_PASTEBOARD'}
    check({'ohos.permission.' + p for p in required} <= permissions.keys(), 'Missing permission')
    clipboard = permissions['ohos.permission.READ_PASTEBOARD']
    check(clipboard.get('reasonId') and clipboard['usedScene']['when'] == 'inuse',
          'Missing clipboard usage description')
    resources = command(sdk / 'toolchains/restool', 'dump', hap)
    check('reason_read_pasteboard' in resources and '用于在终端' in resources, 'Missing resources')
    for file in ['ets/modules.abc', 'resources/rawfile/flutter_assets/AssetManifest.bin']:
        check(archive.getinfo(file).file_size > 0, f'Missing {file}')
    assets = 'resources/rawfile/flutter_assets/'
    asset_manifest = archive.read(assets + 'AssetManifest.bin')
    check(b'.claude/skills/' not in asset_manifest, 'HAP cannot load hidden skill assets')
    help_dir = root / '.claude/skills/serverbox-help'
    for source in help_dir.rglob('*.md'):
        key = 'assets/builtin_skills/serverbox-help/' + source.relative_to(help_dir).as_posix()
        check(key.encode() in asset_manifest, f'Undeclared help asset: {key}')
        check(assets + key in archive.namelist(), f'Missing help asset: {key}')
        check(archive.read(assets + key) == source.read_bytes(), f'Stale help asset: {key}')
    names = {p.name for p in plugins.glob('*.fsba')}
    prefix = 'resources/rawfile/flutter_assets/assets/plugins/'
    check(names and names == {Path(p).name for p in archive.namelist()
                              if p.startswith(prefix) and p.endswith('.fsba')}, 'Plugin set mismatch')
    for name in names:
        check(archive.read(prefix + name) == (plugins / name).read_bytes(), f'Stale {name}')
    for name in [*symbols, 'libflutter.so', 'libapp.so']:
        path = Path(archive.extract('libs/arm64-v8a/' + name, folder))
        elf = command(llvm / 'llvm-readelf', '-h', '-d', path)
        check('AArch64' in elf and 'libc.so.6' not in elf, f'Wrong ABI for {name}')
        if name not in symbols:
            continue
        needed = set(re.findall(r'Shared library: \[(.*?)\]', elf))
        check(needed <= {'libc.so'}, f'Unexpected dependencies of {name}: {needed}')
        missing = dynamic_symbols(path, 'U') - libc
        check(not missing, f'{name} has unresolved symbols: {sorted(missing)}')
        check(symbols[name] in dynamic_symbols(path, 'T'), f'Missing export in {name}')
print(f'Checked {version}, {len(symbols)} app libraries and {len(names)} bundled plugins.')
