import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:fl_lib/fl_lib.dart';
import 'package:server_box/core/sync/database_remote.dart';
import 'package:server_box/data/store/schema.dart';
import 'package:server_box/data/store/sync_recorder.dart';
import 'package:server_box/data/store/sync_themes.dart';

typedef RecordScope = bool Function(String collection);
const _badPage = DatabaseSyncError('Invalid encrypted database page');

/// Local checkpoints use the application's existing encrypted SQLite database.
/// One acknowledged stamp per record supports joining a different workspace
/// with data originally received from a file backend or another device.
class _Progress {
  _Progress(this.id);
  final String id;
  String? get(String name) {
    return SqliteDb.instance.select('SELECT v FROM sync_state WHERE k=?;', ['dbsync:$id:$name']).firstOrNull?['v']
        as String?;
  }

  void put(String name, String value) {
    SqliteDb.instance.execute('INSERT INTO sync_state(k,v) VALUES(?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v;', [
      'dbsync:$id:$name',
      value,
    ]);
  }

  int cursor = 0;
  final ack = <String, String>{};
  void read(String mask) {
    if (get('mask') != mask) return;
    cursor = int.parse(get('cursor') ?? '0');
    ack.addAll((jsonDecode(get('ack') ?? '{}') as Map).cast<String, String>());
  }

  // A legacy install may contain imported preferences with no edit timestamps.
  // Fill only missing stamps. Existing edits and deletions always take priority.
  void seedOnce() {
    if (get('seeded') == '${SchemaVersion.current}') return;
    SyncedStores.seed();
    for (final store in SyncRecorder.syncedStores.values) {
      final c = SyncRecorder.kvOf(store);
      SyncRecorder.seedRecords(c, [
        for (final k in store.keys(includeInternalKeys: false))
          if (!store.isDeviceLocalKey(k)) (k, 0),
      ]);
    }
    put('seeded', '${SchemaVersion.current}');
  }

  void checkpoint(String mask) => SqliteStore.transact(() {
    put('cursor', '$cursor');
    put('ack', jsonEncode(ack));
    put('mask', mask);
  });
}

/// Latest-wins storage uses the same 32-hex-digit hybrid logical clock as
/// SyncRecorder. An encrypted null is a tombstone, not an absent record.
final class DatabaseEngine {
  DatabaseEngine(this.remote, this.carries, this.mask);
  final DatabaseRemote remote;
  final RecordScope carries;
  final String mask;
  late final SyncKeyHandle _key;
  late final _progress = _Progress(remote.workspace);
  static final _stamp = RegExp(r'^[0-9a-f]{32}$');

  String _name(String c, String id) =>
      _key.nameOf(data: utf8.encode(jsonEncode(['sb-record-v1', remote.workspace, c, id])));
  bool _eligible(String c, String id) {
    if (!SyncRecords.keeps(c) || !carries(c)) return false;
    if (!c.startsWith('kv:')) return true;
    final store = SyncRecorder.syncedStores[c.substring(3)];
    return store != null && !store.isInternalKey(id) && !store.isDeviceLocalKey(id);
  }

  Future<({int pulled, int pushed})> run() async {
    if (SchemaVersion.readsAhead) throw const SyncLogTooNew('local');
    if (!FlRust.ready) throw const DatabaseSyncError('Sync runtime is not ready');
    // A run releases its key on completion. Opening a fresh handle already
    // reads and verifies the remote envelope, including a password change.
    _key = await SyncKeyring.ofFiles(remote, create: remote.head == 0);
    _progress.seedOnce();
    _progress.read(mask);
    if (_progress.cursor > remote.head) throw const DatabaseSyncError('Database history moved backwards');
    for (final entry in SyncRecords.kinds.entries) {
      if (carries(entry.key)) entry.value.stamp?.call();
    }
    // Finish reading a bounded view first. No upload follows a failed read.
    int pulled = 0;
    while (_progress.cursor < remote.head) {
      final page = await remote.page(_progress.cursor);
      final rows = page['rows'], next = page['next'];
      if (rows is! List || rows.length > 48 || next is! int || next <= _progress.cursor || next > remote.head) {
        throw _badPage;
      }
      var last = _progress.cursor;
      final ops = <SyncOp>[];
      final ack = <String, String>{};
      for (final raw in rows) {
        if (raw is! Map) throw _badPage;
        final k = raw['k'], h = raw['h'], seq = raw['seq'], value = raw['body'], parts = raw['parts'];
        if (k is! String ||
            !DatabaseRemote.recordPattern.hasMatch(k) ||
            h is! String ||
            !_stamp.hasMatch(h) ||
            seq is! int ||
            seq <= last ||
            seq > next ||
            value is! String ||
            parts is! int) {
          throw _badPage;
        }
        last = seq;
        if (_progress.ack[k] == h) continue;
        final sealed = base64Decode(await remote.body(value, parts));
        if (parts != 0 && _key.nameOf(data: sealed) != value) throw _badPage;
        final plain = await _key.open(sealed: sealed);
        final record = jsonDecode(utf8.decode(plain));
        if (record is! Map ||
            record['h'] != h ||
            record['db'] != remote.workspace ||
            record['c'] is! String ||
            record['id'] is! String ||
            !record.containsKey('d')) {
          throw _badPage;
        }
        final c = record['c'] as String, id = record['id'] as String;
        if (_name(c, id) != k) throw _badPage;
        if (!_eligible(c, id)) continue;
        if (record['schema'] is! int || (record['schema'] as int) > SchemaVersion.current) {
          throw SyncLogTooNew('${record['schema']}');
        }
        ops.add((c: c, id: id, h: h, d: record['d']));
        ack[k] = h;
      }
      if (page['more'] != (next < remote.head) || (next < remote.head && last != next)) throw _badPage;
      if (ops.isNotEmpty) {
        await SyncRecords.apply(ops);
        // External file adapters can report a write failure by leaving the
        // prior stamp in place. Never advance past that record.
        final installed = SyncRecorder.stampsOf(ops.map((o) => (o.c, o.id)));
        for (final op in ops) {
          // Theme store downloads have their own durable queue and backoff.
          if (op.c == SyncThemes.c && SyncThemes.queued(op.id, op.h)) continue;
          if ((installed[(op.c, op.id)] ?? '').compareTo(op.h) < 0) {
            throw const DatabaseSyncError('A record could not be applied. Retry to resume.');
          }
        }
      }
      pulled += ops.length;
      _progress.ack.addAll(ack);
      _progress.cursor = next;
      _progress.checkpoint(mask);
    }
    await SyncRecords.afterRead?.call(carries);
    final read = SyncRecords.reader();
    final batch = <Map<String, Object>>[];
    int size = 0, pushed = 0;
    Future<void> flush() async {
      if (batch.isEmpty) return;
      await remote.push(batch);
      for (final row in batch) {
        _progress.ack[row['k'] as String] = row['h'] as String;
      }
      pushed += batch.length;
      _progress.checkpoint(mask);
      batch.clear();
      size = 0;
    }

    for (final row in SyncRecorder.all()) {
      final (:c, :id, :hlc) = row;
      if (!_eligible(c, id)) continue;
      final k = _name(c, id);
      if ((_progress.ack[k] ?? '').compareTo(hlc) >= 0) continue;
      final value = await read(c, id);
      if (identical(value, SyncRecords.silent)) continue;
      if (identical(value, SyncRecords.unread)) throw const DatabaseSyncError('Local files unavailable. Retry later.');
      if (SyncRecorder.stampsOf([(c, id)])[(c, id)] != hlc) continue;
      final payload = Uint8List.fromList(
        utf8.encode(
          jsonEncode({'db': remote.workspace, 'schema': SchemaVersion.current, 'c': c, 'id': id, 'h': hlc, 'd': value}),
        ),
      );
      final sealed = await _key.seal(plain: payload);
      var body = base64Encode(sealed);
      var parts = 0;
      if (body.length > 24576) {
        final blob = _key.nameOf(data: sealed);
        const maxPart = DatabaseRemote.chunkSize;
        if (body.length > maxPart * DatabaseRemote.maxChunks) {
          throw const DatabaseSyncError('Attachment exceeds the database limit');
        }
        for (var offset = 0; offset < body.length; offset += maxPart) {
          await remote.putChunk(blob, parts++, body.substring(offset, min(offset + maxPart, body.length)));
        }
        body = blob;
      }
      if (batch.length >= 96 || size + body.length > 900 * 1024) await flush();
      batch.add({'k': k, 'h': hlc, 'body': body, 'parts': parts});
      size += body.length + 160;
    }
    await flush();
    return (pulled: pulled, pushed: pushed);
  }
}
