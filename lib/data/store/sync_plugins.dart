import 'package:fl_lib/fl_lib.dart';
import 'package:server_box/core/plugin/plugin_backup.dart';
import 'package:server_box/data/store/stores.dart';

/// PluginBackup filters executable code, host paths and privileged grants.
/// Keep the plugin service's existing coherent snapshot as one record.
abstract final class SyncPlugins {
  static const collection = 'plugin-settings';
  static const _id = 'configuration';

  static void stamp() {
    final updated = Stores.setting.pluginStateUpdatedAtMs.fetch();
    if (updated <= 0) return;
    // On an existing install preserve the original edit time. Opening the app
    // on a second device must not turn its older layout into a fresh edit.
    if (SyncRecorder.stampsOf([(collection, _id)]).isEmpty) {
      SyncRecorder.seedRecords(collection, [(_id, updated)]);
      SyncRecorder.see(collection, _id, '$updated');
      return;
    }
    SyncRecorder.stampChanged(collection, {_id: '$updated'});
  }

  static Future<Object?> read(String id) async {
    if (id != _id) return SyncRecords.silent;
    return PluginBackup.exportSnapshot();
  }

  static Future<void> install(List<SyncOp> ops) async {
    for (final op in ops) {
      if (op.id != _id || op.d is! Map) continue;
      final v = Map<String, Object?>.from(op.d! as Map);
      if (v['schema'] != PluginBackup.schemaVersion) throw const SyncLogTooNew('plugin');
      await PluginBackup.restoreSnapshot(v, force: true);
      SyncRecorder.see(collection, _id, '${Stores.setting.pluginStateUpdatedAtMs.fetch()}');
      SyncRecorder.receiving(op.h, () => SyncRecorder.record(collection, _id));
    }
  }
}
