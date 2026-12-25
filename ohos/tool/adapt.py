"""Apply Harmony-only adaptations to local copies of the resolved packages."""
import json
import shutil
import sys
from pathlib import Path
from urllib.parse import unquote, urlparse
import yaml
from terminal import adapt_terminal

tools = Path(__file__).resolve().parent
build = tools.parents[1] / 'build/harmony'
app = build / 'app'
config = app / '.dart_tool/package_config.json'
packages = json.loads(config.read_text())['packages']
spec = yaml.safe_load((app / 'pubspec.yaml').read_text())
overrides = spec['dependency_overrides']


def local(name):
    item = next(p for p in packages if p['name'] == name)
    path = (config.parent / unquote(urlparse(item['rootUri']).path)).resolve()
    if path.is_relative_to(app):
        return path
    dest = app / 'vendor' / name
    if dest.is_dir():
        shutil.rmtree(dest)
    shutil.copytree(path, dest, ignore=shutil.ignore_patterns(
        '.git', 'build', '.dart_tool', 'example', 'target'))
    overrides[name] = {'path': str(dest.relative_to(app))}
    return dest


def replace(path, old, new):
    text = path.read_text()
    if text.count(old) != 1:
        raise ValueError(f'Check {path}: expected one occurrence of {old!r}')
    path.write_text(text.replace(old, new))


# HAP packaging omits dot-directories even when the Flutter asset manifest
# advertises their files. Keep the logical skill ID, move only the asset root.
skill_root = 'assets/builtin_skills/'
shutil.copytree(app / '.claude/skills/serverbox-help', app / skill_root / 'serverbox-help',
                dirs_exist_ok=True)
spec['flutter']['assets'] = [
    asset.replace('.claude/skills/', skill_root, 1) if asset.startswith('.claude/skills/') else asset
    for asset in spec['flutter']['assets']
]

# The app imports the hosted Material and Cupertino packages. Their platform
# switches must also handle the Flutter OH enum value. Refuse drifting sources.
for pin, files in yaml.safe_load((tools / 'platforms.yaml').read_text()).items():
    name, version = pin.rsplit('-', 1)
    package = local(name)
    if yaml.safe_load((package / 'pubspec.yaml').read_text())['version'] != version:
        raise ValueError(f'Update platforms.yaml for {pin}')
    for file, cases in files.items():
        source = package / 'lib' / file
        lines = source.read_text().splitlines(keepends=True)
        for rule in cases:
            number, platform = rule.split(':')
            index = int(number) - 1
            case = 'TargetPlatform.' + platform
            line = lines[index]
            if case not in line or 'TargetPlatform.ohos' in line:
                raise ValueError(f'Check {pin}/{file}:{number}')
            if 'case ' + case + ':' in line:
                indent = line[:len(line) - len(line.lstrip())]
                lines[index] = indent + 'case TargetPlatform.ohos:\n' + line
            else:
                lines[index] = line.replace(case, case + ' || TargetPlatform.ohos')
        source.write_text(''.join(lines))

adapt_terminal(app / "vendor/xterm_plus/lib/src/terminal_view.dart", replace)

platform = app / 'packages/fl_lib/lib/src/core/utils/platform'
replace(platform / 'base.dart', '  android,', '  android,\n  ohos,')
replace(platform / 'base.dart', "'android' => android,", "'android' => android,\n      'ohos' => ohos,")
replace(platform / 'base.dart', 'Pfs.ios || Pfs.type == Pfs.android;', 'Pfs.ios || Pfs.type == Pfs.android || Pfs.type == Pfs.ohos;')
replace(platform / 'arch.dart', 'case Pfs.ios:', 'case Pfs.ios || Pfs.ohos:')
replace(app / 'packages/fl_lib/lib/src/model/update.dart', 'case Pfs.web || Pfs.fuchsia', 'case Pfs.ohos || Pfs.web || Pfs.fuchsia')
replace(app / 'packages/fl_tty/lib/src/exec/local_shell.dart', 'if (Platform.isIOS) return false;', "if (Platform.isIOS || Platform.operatingSystem == 'ohos') return false;")

# The default method-channel implementation delegates to EntryAbility's
# Asset Store plugin. None of the Android/Apple options apply on OHOS.
replace(local('flutter_secure_storage') / 'lib/flutter_secure_storage.dart',
        'throw UnsupportedError(_unsupportedPlatform);',
        'if (defaultTargetPlatform == TargetPlatform.ohos) return const {};\n      throw UnsupportedError(_unsupportedPlatform);')
picker = local('file_picker_ohos')
replace(picker / 'pubspec.yaml', 'resolution: workspace', '')
picker_dart = picker / 'lib/src/file_picker_ohos.dart'
replace(picker_dart, '    Function(FilePickerStatus)? onFileSaving,',
        '    List<String>? allowedExtensions,\n    DarwinOptions darwinOptions = const DarwinOptions(),\n    Function(FilePickerStatus)? onFileSaving,')
replace(picker_dart, '"fileType": mimeType,', '"fileType": mimeType,\n            "allowedExtensions": allowedExtensions,')
replace(picker / 'ohos/src/main/ets/components/plugin/FilePickerDelegate.ets',
        'documentSaveOptions.newFileNames = sourceFileNameList;',
        'documentSaveOptions.newFileNames = fileNameArray.length > 0 ? fileNameArray : sourceFileNameList;')

for package, library in {
    'server_box': 'sbm_ffi', 'fl_lib': 'fl_lib_ffi', 'fl_pi_llm': 'fl_pi_llm',
    'fl_tty': 'fl_tty', 'rage': 'rage_ffi', 'sqlite3': 'sqlite3',
    'cnativeapi': None, 'hive_ce_flutter': None,
}.items():
    hook = local(package) / 'hook'
    shutil.copyfile(tools / 'bundle.dart', hook / 'build.dart')
    if library:
        filename = f'lib{library}.so'
        shutil.copyfile(build / 'native' / filename, hook / filename)

(app / 'pubspec.yaml').write_text(yaml.safe_dump(spec, sort_keys=False))
for plugin in Path(sys.argv[1]).glob('*.fsba'):
    shutil.copyfile(plugin, app / 'assets/plugins' / plugin.name)
shutil.copyfile(build / 'native/libserverbox_tsnet.so', app / 'hook/libserverbox_tsnet.so')
