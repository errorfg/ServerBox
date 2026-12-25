import 'dart:convert';
import 'dart:io';

import 'package:fl_lib/fl_lib.dart' show SyncRecorder;
import 'package:fl_pi_llm_ui/fl_pi_llm_ui.dart' show Skills;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:server_box/data/store/sync_skills.dart';
import 'package:server_box/view/agent/host.dart';

import '../../helpers/llm_lib_helper.dart';
import '../../helpers/test_db.dart';

/// The skill the Agent ships with: read from the assets, which are the files
/// in `.claude/skills/`, and pointing at documentation that exists.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadLlmLibForTest);

  test('a missing HAP asset leaves the built-in unacknowledged until the repaired bundle is available', () async {
    await openTestDb();
    addTearDown(closeTestDb);
    final dir = await Directory.systemTemp.createTemp('sb-help-retry-');
    addTearDown(() => dir.delete(recursive: true));
    Skills.root = dir.path;
    const id = 'serverbox-help';
    const stamp = '00000000000200000000000000000001';
    const root = 'assets/builtin_skills/$id/';
    final original = (await SyncSkills.builtinSkills()).single;
    final files = {for (final entry in original.files.entries) '$root${entry.key}': entry.value};
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var missing = true;
    rootBundle.evict('AssetManifest.bin');
    addTearDown(() {
      messenger.setMockMessageHandler('flutter/assets', null);
      rootBundle.evict('AssetManifest.bin');
    });
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      final name = utf8.decode(Uint8List.sublistView(message!));
      if (name == 'AssetManifest.bin') {
        return const StandardMessageCodec().encodeMessage({for (final key in files.keys) key: []});
      }
      if (missing && name.endsWith('/SKILL.md')) return null;
      return files.containsKey(name) ? ByteData.sublistView(files[name]!) : null;
    });
    Future<void> restore() => SyncSkills.installSynced([
      (c: SyncSkills.c, id: id, h: stamp, d: {
        'lock': {
          'source': {'type': 'builtin'},
          'enabled': false,
        },
      }),
    ]);
    await expectLater(restore(), throwsA(isA<MissingBuiltinSkillAssets>()));
    expect(SyncRecorder.stampsOf([(SyncSkills.c, id)]), isEmpty);
    missing = false;
    await restore();
    expect(Skills.byDir(id)?.builtin, isTrue);
    expect(Skills.byDir(id)?.enabled, isFalse);
    expect(SyncRecorder.stampsOf([(SyncSkills.c, id)])[(SyncSkills.c, id)], stamp);
  });

  test('sync restores a built-in switch before the first Agent session', () async {
    await openTestDb();
    addTearDown(closeTestDb);
    final dir = await Directory.systemTemp.createTemp('sb-builtin-');
    addTearDown(() => dir.delete(recursive: true));
    Skills.root = dir.path;
    const id = 'serverbox-help';
    const stamp = '00000000000100000000000000000001';
    expect(Skills.byDir(id), isNull);
    await SyncSkills.installSynced([
      (
        c: SyncSkills.c,
        id: id,
        h: stamp,
        d: {
          'lock': {
            'source': {'type': 'builtin'},
            'enabled': false,
          },
        },
      ),
    ]);
    expect(Skills.byDir(id)?.builtin, isTrue);
    expect(Skills.byDir(id)?.enabled, isFalse);
    expect(SyncSkills.read(id), isNotNull);
    expect(SyncRecorder.stampsOf([(SyncSkills.c, id)])[(SyncSkills.c, id)], stamp);
  });

  test('serverbox-help is shipped whole', () async {
    final skills = await LlmHost.builtinSkills();
    expect(skills.map((s) => s.name), ['serverbox-help']);
    expect(
      skills.single.files.keys,
      unorderedEquals(['SKILL.md', 'references/app.md', 'references/monitor.md']),
      reason: 'a file added to the skill needs its directory in pubspec.yaml',
    );
  });

  test('every documentation page it links to exists', () async {
    final skill = (await LlmHost.builtinSkills()).single;
    final text = skill.files.values.map(utf8.decode).join('\n');
    final links = RegExp(r'(?:https://serverbox\.lollipopkit\.com)?(/docs/[a-z0-9/-]+/)').allMatches(text);
    final pages = {for (final m in links) m[1]!};
    expect(pages, isNotEmpty);
    for (final page in pages) {
      final path = 'docs/src/content/docs/${page.substring('/docs/'.length, page.length - 1)}';
      // A page, or a section's index.
      final exists = page == '/docs/' ||
          ['.md', '.mdx', '/index.md', '/index.mdx'].any((ext) => File('$path$ext').existsSync());
      expect(exists, isTrue, reason: '$page has no $path.md(x)');
    }
  });
}
