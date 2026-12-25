"""Prepare a private Flutter project so other SDKs and submodules stay untouched."""
import json
from pathlib import Path
import shutil
import subprocess
from urllib.parse import unquote, urlparse

import yaml

root = Path(__file__).resolve().parents[2]
build = root / 'build/harmony'
work = build / 'app'
work.mkdir(parents=True, exist_ok=True)


def sync(src, dest):
    dest.mkdir(parents=True, exist_ok=True)
    subprocess.run([
        'rsync', '-a', '--delete', '--exclude=.git', '--exclude=.dart_tool',
        '--exclude=build', '--exclude=target', '--exclude=oh_modules',
        '--exclude=.hvigor', '--exclude=.venv', '--exclude=node_modules',
        f'{src}/', f'{dest}/',
    ], check=True)


for name in ['lib', 'assets', 'packages', 'ohos', 'hook', 'test', '.claude/skills/serverbox-help']:
    sync(root / name, work / name)
for name in ['pubspec.lock', 'analysis_options.yaml', 'l10n.yaml']:
    shutil.copyfile(root / name, work / name)

spec = yaml.safe_load((root / 'pubspec.yaml').read_text())
overlay = yaml.safe_load((root / 'ohos/pubspec_ohos.yaml').read_text())
for section, deps in overlay.items():
    spec.setdefault(section, {}).update(deps)
(work / 'pubspec.yaml').write_text(yaml.safe_dump(spec, sort_keys=False))
version, number = spec['version'].split('+')
manifest = work / 'ohos/AppScope/app.json5'
data = json.loads(manifest.read_text())
data['app'].update(versionCode=int(number), versionName=version)
manifest.write_text(json.dumps(data, indent=2) + '\n')

# First resolution discovers exactly which sources to copy. The second one
# uses local path overrides, including for packages pinned to git revisions.
config = work / '.dart_tool/package_config.json'
offline = subprocess.run(['flutter', 'pub', 'get', '--offline'], cwd=work)
if offline.returncode:
    subprocess.run(['flutter', 'pub', 'get'], cwd=work, check=True)
packages = json.loads(config.read_text())['packages']
rage = next(p for p in packages if p['name'] == 'rage')
src = Path(unquote(urlparse(rage['rootUri']).path))
sync(src / 'rust', build / 'rage')
with (build / 'rage/Cargo.toml').open('a') as manifest_file:
    manifest_file.write('\n[workspace]\n')

pi = work / 'packages/fl_pi_llm/fl_pi_llm/rust/Cargo.toml'
mobile = 'target_os = "ios", target_os = "android"'
text = pi.read_text()
if text.count(mobile) != 1:
    raise ValueError('Check the QuickJS bindgen target list')
pi.write_text(text.replace(mobile, mobile + ', target_env = "ohos"'))

# Scope the NDK flags to SQLite3MC rather than every C dependency of QuickJS.
builder = pi.with_name('build.rs')
shutil.copyfile(root / 'ohos/tool/ohos_sqlite.h', pi.with_name('ohos_sqlite.h'))
text = builder.read_text()
compile_sqlite = 'build.warnings(false).compile("sqlite3mc");'
if text.count(compile_sqlite) != 1:
    raise ValueError('Check SQLite3MC build flags')
builder.write_text(text.replace(compile_sqlite,
    'build.flag("-march=armv8-a+crypto").flag("-include").flag("ohos_sqlite.h");\n    ' + compile_sqlite))
