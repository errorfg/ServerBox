import 'dart:async';
import 'dart:convert';

import 'package:fl_lib/fl_lib.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:server_box/core/sync/category.dart';
import 'package:server_box/core/sync/database_engine.dart';
import 'package:server_box/core/sync/database_remote.dart';
import 'package:server_box/data/store/schema.dart';
import 'package:server_box/data/store/stores.dart';
import 'package:server_box/data/store/sync_skills.dart';

final databaseSync = DatabaseSync();

/// Device-only editor state. A failed test or a closed page must not replace
/// the account used in the background.
final class DatabaseDraft {
  const DatabaseDraft(this.url, this.password, this.groups, {this.saved = false});
  final String url;
  final String password;
  final Map<SyncCategory, bool> groups;
  final bool saved;
  static const _key = 'sb_record_draft_v1';
  static Future<void>? _pending;

  static Future<void> _queue(Future<void> Function() op) {
    final write = (_pending ?? Future<void>.value()).then((_) => op());
    final tail = write.catchError((Object _) {});
    _pending = tail;
    unawaited(
      tail.then((_) {
        if (identical(_pending, tail)) _pending = null;
      }),
    );
    return write;
  }

  static Future<DatabaseDraft> load({bool activeOnly = false}) async {
    if (_pending case final write?) await write;
    final draft = activeOnly ? null : await SecureStore.storage.read(key: _key);
    final saved = draft ?? await SecureStore.storage.read(key: DatabaseSync._credentials);
    final data = saved == null ? const {} : jsonDecode(saved) as Map;
    final groups = data['groups'] as Map?;
    return DatabaseDraft(data['origin'] as String? ?? '', data['token'] as String? ?? '', {
      for (final c in SyncCategory.values) c: groups?[c.name] as bool? ?? DatabaseSync.scope(c).get(),
    }, saved: draft != null);
  }

  Future<void> save() {
    final value = jsonEncode({
      'origin': url,
      'token': password,
      'groups': {for (final e in groups.entries) e.key.name: e.value},
    });
    return _queue(() => SecureStore.storage.write(key: _key, value: value));
  }

  static Future<void> clear() => _queue(() => SecureStore.storage.delete(key: _key));
}

/// The provider address and sync token only bootstrap this installation.
/// They never enter app preferences, exports or the synced record set.
final class DatabaseSync extends ChangeNotifier {
  static const enabled = PrefPropDefault('database_sync', false, updateLastUpdateTsOnSetProp: false);
  static const _credentials = 'sb_record_server_v1';
  static const _time = PrefPropDefault('database_sync_success', 0, updateLastUpdateTsOnSetProp: false);
  static PrefPropDefault<bool> scope(SyncCategory c) =>
      PrefPropDefault('database_sync_${c.name}', true, updateLastUpdateTsOnSetProp: false);
  static Set<SyncCategory> selected([Map<SyncCategory, bool>? requested]) => {
    for (final c in SyncCategory.values)
      if ((requested?[c] ?? scope(c).get()) &&
          (c != SyncCategory.passphrases || Stores.setting.rememberKeyPassphrase.fetch()))
        c,
  };

  DatabaseAccount? _saved;
  String? _database;
  Timer? _delay;
  Timer? _tick;
  AppLifecycleListener? _lifecycle;
  Future<void>? _inFlight;
  bool _pending = false;
  bool _ready = false;
  late final _on = enabled.listenable();
  late final _switches = Listenable.merge([
    for (final c in SyncCategory.values) scope(c).listenable(),
    Stores.setting.rememberKeyPassphrase.listenable(),
    Stores.setting.pluginStateUpdatedAtMs.listenable(),
    Stores.setting.fontPath.listenable(),
    Stores.setting.sshBgImage.listenable(),
    Stores.setting.appCustomBackgroundPath.listenable(),
    Stores.setting.appImportedFontPath.listenable(),
  ]);
  DatabaseRemote? _active;
  bool _connecting = false;
  bool get connecting => _connecting;
  Object? failure;
  int? lastAt;
  ({int pulled, int pushed})? lastTransfer;
  String? get origin => _saved?.origin.origin;
  String? get keyId => _database == null ? null : 'serverbox-db-$_database';

  /// Export the last successful connection, never an unfinished edit.
  Future<DatabaseAccount> accountForSharing() async {
    if (_saved == null) await _load();
    final account = _saved;
    if (!enabled.get() || account == null || _database == null) {
      throw const DatabaseSyncError('No active database');
    }
    return DatabaseAccount(account.origin.origin, account.token, expectedWorkspace: _database);
  }

  bool get running => _inFlight != null;
  bool get _wanted => enabled.get() && SqliteDb.isOpen && !SchemaVersion.readsAhead;

  Future<void> _load() async {
    final stored = await SecureStore.storage.read(key: _credentials);
    if (stored == null) return;
    final v = jsonDecode(stored) as Map;
    _saved = DatabaseAccount(v['origin'] as String, v['token'] as String);
    _database = v['workspace'] as String;
    final at = _time.get();
    lastAt = at > 0 ? at : null;
  }

  void init() {
    if (_ready) return;
    _ready = true;
    SyncRecorder.onLocal.add(schedule);
    _on.addListener(_switch);
    _switches.addListener(schedule);
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(sync()));
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (state == null || state == AppLifecycleState.resumed) unawaited(sync());
    });
    _switch();
  }

  void _switch() {
    if (!_wanted) {
      _delay?.cancel();
      _pending = false;
      _active?.close();
      return;
    }
    unawaited(sync());
  }

  void schedule() {
    if (!_wanted) return;
    _delay?.cancel();
    _delay = Timer(const Duration(seconds: 2), () => unawaited(sync()));
  }

  Future<void> sync() async {
    if (!_wanted) return;
    if (_inFlight case final current?) {
      _pending = true;
      await current;
      return;
    }
    await _start();
  }

  /// Verify with a real pull/push before replacing the saved configuration.
  Future<void> checkSaved() async {
    if (_inFlight case final current?) await current;
    if (running) throw const DatabaseSyncError('A sync is already running');
    await _start();
    if (failure case final error?) throw error;
  }

  Future<void> connect(DatabaseAccount account, {Map<SyncCategory, bool>? groups}) async {
    if (_inFlight case final current?) await current;
    if (running) throw const DatabaseSyncError('A sync is already running');
    await _start(account, groups);
    if (failure case final error?) throw error;
  }

  Future<void> _start([DatabaseAccount? candidate, Map<SyncCategory, bool>? requested]) async {
    _connecting = candidate != null;
    final current = _run(candidate, requested);
    _inFlight = current;
    notifyListeners();
    try {
      await current;
    } finally {
      _connecting = false;
      _inFlight = null;
      notifyListeners();
      if (_pending) {
        _pending = false;
        schedule();
      }
    }
  }

  Future<void> _run(DatabaseAccount? candidate, Map<SyncCategory, bool>? requested) async {
    failure = null;
    DatabaseRemote? remote;
    String? key;
    try {
      if (SchemaVersion.readsAhead) throw const SyncLogTooNew('local');
      if (candidate == null && _saved == null) await _load();
      final account = candidate ?? _saved;
      if (account == null) throw const DatabaseSyncError('Configure your database connection');
      final db = DatabaseRemote(account);
      _active = remote = db;
      await db.connect(expected: candidate == null ? _database : null);
      key = db.id;
      final groups = selected(requested);
      final mask = '${SchemaVersion.current}/${groups.map((g) => g.name).join(',')}';
      bool carries(String c) {
        final group = SyncCategory.of(c);
        return group == null || groups.contains(group);
      }

      final transfer = await DatabaseEngine(db, carries, mask).run();
      if (candidate != null) {
        await SecureStore.storage.write(
          key: _credentials,
          value: jsonEncode({'origin': candidate.origin.origin, 'token': candidate.token, 'workspace': db.workspace}),
        );
        _saved = candidate;
        _database = db.workspace;
        if (requested != null) {
          for (final entry in requested.entries) {
            await scope(entry.key).set(entry.value);
          }
        }
      }
      lastAt = DateTime.now().millisecondsSinceEpoch;
      lastTransfer = transfer;
      await _time.set(lastAt!);
    } catch (e) {
      // Do not surface a raw HTTP exception, key material or decrypted data.
      failure = switch (e) {
        SyncPasswordMismatch() ||
        SyncPasswordMissing() ||
        SyncKeyNotHere() ||
        SyncLogTooNew() ||
        MissingBuiltinSkillAssets() ||
        DatabaseSyncError() => e,
        _ => const DatabaseSyncError('Database sync interrupted. No unread page was acknowledged.'),
      };
    } finally {
      if (key != null) SyncKeyring.release(key);
      remote?.close();
      _active = null;
    }
  }

  @override
  void dispose() {
    _delay?.cancel();
    _tick?.cancel();
    _lifecycle?.dispose();
    _active?.close();
    if (_ready) {
      SyncRecorder.onLocal.remove(schedule);
      _on.removeListener(_switch);
      _switches.removeListener(schedule);
    }
    super.dispose();
  }
}
