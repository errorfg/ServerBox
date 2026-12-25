import 'package:fl_lib/fl_lib.dart';
import 'package:fl_pi_llm_ui/fl_pi_llm_ui.dart' show FlPiLlm, FoundSkill, SkillDiscovery, Skills;
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart';

/// An incomplete application bundle can be repaired by updating the app.
final class MissingBuiltinSkillAssets implements Exception {
  const MissingBuiltinSkillAssets();
}

/// The Agent's skills, synced as records of their own (`skill`, by
/// directory): files and all, so one installed from a folder or a file
/// reaches a device that has neither.
abstract final class SyncSkills {
  static const c = 'skill';

  // HarmonyOS omits hidden directories in HAPs. Resolve the asset root
  // from the current bundle so exported skill IDs stay platform independent.
  static const _regularRoot = '.claude/skills/';
  static const _hapRoot = 'assets/builtin_skills/';

  /// The skills this app ships — `serverbox-help`: how to use the app and run
  /// the Monitor agent. Read from the assets, which are the files Claude Code
  /// reads in the repository, so the two cannot drift apart.
  static Future<List<FoundSkill>> builtinSkills() async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final assets = manifest.listAssets();
    final root = assets.any((a) => a.startsWith(_hapRoot)) ? _hapRoot : _regularRoot;
    final assetPaths = assets.where((a) => a.startsWith(root)).toList();
    if (!assetPaths.contains('${root}serverbox-help/SKILL.md')) throw const MissingBuiltinSkillAssets();
    final loaded = await Future.wait(
      assetPaths.map((a) async {
        try {
          final data = await rootBundle.load(a);
          return MapEntry(a.substring(root.length), Uint8List.sublistView(data));
        } on FlutterError {
          throw const MissingBuiltinSkillAssets();
        }
      }),
    );
    final files = Map<String, Uint8List>.fromEntries(loaded);
    final skills = <FoundSkill>[];
    for (final dir in {for (final p in files.keys) p.split('/').first}) {
      skills.addAll(SkillDiscovery.find(files, path: dir).take(1));
    }
    return skills;
  }

  // Sync can run before a user has opened the Agent. Loading its library
  // makes the skill parser available without starting an Agent session.
  static bool _restoring = false;

  static Future<void> installSynced(List<SyncOp> ops) async {
    await FlPiLlm.loadLibrary();
    _restoring = true;
    try {
      // The wire representation only carries the switch for a built-in.
      // Seed missing assets from this build before applying the switch.
      final missingBuiltin = ops.any((op) {
        if (op.d case {'lock': {'source': {'type': 'builtin'}}}) return Skills.byDir(op.id) == null;
        return false;
      });
      if (missingBuiltin) await Skills.syncBuiltin(await builtinSkills());
      install(ops);
    } finally {
      _restoring = false;
    }
  }

  /// Stamps each skill installed, changed, switched or removed here since it
  /// was last seen. While the lock cannot be read, the skills it listed may
  /// be lost here, not removed by the user ([SyncRecorder.loseSeen]).
  static void stamp({bool notify = false}) {
    if (Skills.fingerprints case final now?) {
      SyncRecorder.stampChanged(c, now, notify: notify);
    } else {
      SyncRecorder.loseSeen(c);
    }
  }

  static bool _following = false;

  /// Sends a skill installed, switched or removed here as it happens.
  static void follow() {
    if (_following) return;
    _following = true;
    SyncRecorder.follow(Skills.changes, () {
      if (!_restoring) stamp(notify: true);
    });
  }

  /// [dir]'s skill as an op carries it, null when it was removed;
  /// [SyncRecords.unread] while the skills cannot be read, and
  /// [SyncRecords.silent] for one that went with what was lost
  /// ([SyncRecorder.wasLost]): neither is a removal.
  static Object? read(String dir) {
    if (Skills.fingerprints == null) return SyncRecords.unread;
    final skill = Skills.export(dir);
    if (skill == null && SyncRecorder.wasLost(c, dir)) return SyncRecords.silent;
    return skill;
  }

  /// Puts the skills [ops] carry here, or removes them; each recorded at its
  /// op's stamp.
  static void install(List<({String c, String id, String h, Object? d})> ops) {
    for (final op in ops) {
      try {
        Skills.import(op.id, switch (op.d) {
          final Map<Object?, Object?> d => d.cast<String, Object?>(),
          _ => null,
        });
        SyncRecorder.forgetLost(c, op.id);
        SyncRecorder.see(c, op.id, Skills.fingerprints?[op.id]);
        SyncRecorder.receiving(op.h, () => SyncRecorder.record(c, op.id));
      } catch (e, s) {
        Loggers.app.warning('Sync skipped skill ${op.id}', e, s);
      }
    }
  }
}
