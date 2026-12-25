// Run with flutter test test/database_sync_e2e.dart after npm ci in sync_server.
// No live cloud account, user database, SSH key or external phone is involved.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_lib/fl_lib.dart';
import 'package:fl_lib/theme.dart' show ThemePackages;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:server_box/core/plugin/plugin_backup.dart';
import 'package:server_box/core/service/theme_host.dart';
import 'package:server_box/core/sync/category.dart';
import 'package:server_box/core/sync/database.dart';
import 'package:server_box/core/sync/database_engine.dart';
import 'package:server_box/core/sync/database_qr.dart';
import 'package:server_box/core/sync/database_remote.dart';
import 'package:server_box/data/model/server/private_key_info.dart';
import 'package:server_box/data/model/server/snippet.dart';
import 'package:server_box/data/store/stores.dart';
import 'package:server_box/data/store/sync_recorder.dart';
import 'package:server_box/data/store/sync_records.dart';
import 'package:server_box/data/store/sync_themes.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fsbt.dart';
import 'helpers/route_fixture.dart';

class _FixtureTrust extends HttpOverrides {
  _FixtureTrust(this.trusted);
  final SecurityContext trusted;

  @override
  HttpClient createHttpClient(SecurityContext? context) => super.createHttpClient(trusted);
}

Future<void> closeDevice() async {
  KvStore.onEdit = null;
  await Future<void>.delayed(Duration.zero);
  if (SqliteDb.isOpen) {
    await getIt.reset();
    await SqliteDb.close();
  }
}

Future<void> device(String name, {String password = 'backup-only-test'}) async {
  await closeDevice();
  final folder = await Directory.systemTemp.createTemp('serverbox-db-$name-');
  addTearDown(() => folder.delete(recursive: true));
  SyncThemes.root = folder.path;
  await (await SharedPreferences.getInstance()).clear();
  SecureProp.legacyApart = false;
  FlutterSecureStorage.setMockInitialValues({SecureStoreProps.bakPwd.key: password});
  SecureProp.resetRateLimits();
  SyncKeyring.resetForTest();
  SyncKeyring.init(label: 'ServerBox sync key');
  SqliteDb.openInMemory();
  await Stores.init();
  SyncRecorder.resetForTest();
  SyncedStores.install();
  ServerSyncRecords.install();
  SyncCategory.define();
  initThemeHost();
}

void main() {
  setUpAll(() async {
    final root = await Directory.systemTemp.createTemp('serverbox-db-');
    Paths.doc = root.path;
    Paths.img = '${root.path}/img';
    Paths.font = '${root.path}/font';
    addTearDown(() => root.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    await PrefStore.shared.init();
  });
  late DatabaseAccount account;
  setUp(() async {
    final proc = await Process.start('node', ['test/fixture.js'], workingDirectory: 'sync_server');
    unawaited(proc.stderr.drain<void>());
    addTearDown(() async {
      await proc.stdin.close();
      await proc.exitCode.timeout(
        const Duration(seconds: 6),
        onTimeout: () {
          proc.kill();
          return -1;
        },
      );
    });
    final first = await proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .firstWhere((l) => l.startsWith('{'))
        .timeout(const Duration(seconds: 12));
    final fixture = jsonDecode(first) as Map;
    account = DatabaseAccount(fixture['url'] as String, fixture['token'] as String);
  });
  tearDown(() async {
    SyncThemes.root = null;
    await closeDevice();
  });

  Future<({int pulled, int pushed})> run({bool settings = true, bool secrets = true}) async {
    final remote = DatabaseRemote(account);
    await remote.connect();
    try {
      return await DatabaseEngine(
        remote,
        (c) => switch (SyncCategory.of(c)) {
          SyncCategory.settings => settings,
          SyncCategory.secrets => secrets,
          _ => true,
        },
        '$settings-$secrets',
      ).run();
    } finally {
      SyncKeyring.release(remote.id);
      remote.close();
    }
  }

  test('a QR joins a second device to the same D1 and rejects a changed workspace', () async {
    // Give the loopback Worker the same HTTPS boundary as a deployment.
    const certs = 'test/fixtures/virt_tls';
    final tls = SecurityContext()
      ..useCertificateChain('$certs/leaf.pem')
      ..usePrivateKey('$certs/leaf.key');
    final trusted = SecurityContext()..setTrustedCertificates('$certs/ca.pem');
    final proxy = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, tls);
    final upstream = HttpClient();
    addTearDown(() async {
      await proxy.close(force: true);
      upstream.close(force: true);
    });
    proxy.listen((request) async {
      final uri = account.origin.replace(path: request.uri.path, query: request.uri.query);
      final out = await upstream.openUrl(request.method, uri);
      for (final header in ['authorization', 'x-workspace', 'x-key-version', 'content-type']) {
        final value = request.headers.value(header);
        if (value != null) out.headers.set(header, value);
      }
      await out.addStream(request);
      final result = await out.close();
      request.response.statusCode = result.statusCode;
      await result.pipe(request.response);
    });
    // Use the fixture CA only for the duration of this test.
    await HttpOverrides.runWithHttpOverrides(() async {
      const unlock = 'fixture password';
      await device('qr-export', password: unlock);
      Stores.setting.colorSeed.put(0xff337799);
      final owner = DatabaseSync();
      await owner.connect(DatabaseAccount('https://127.0.0.1:${proxy.port}', account.token));
      await DatabaseSync.enabled.set(true);
      final code = await DatabaseQr.encode(await owner.accountForSharing(), unlock);
      await DatabaseSync.enabled.set(false);
      await device('qr-import', password: unlock);
      final scanned = await DatabaseQr.decode(code, unlock);
      final receiver = DatabaseSync();
      final wrong = DatabaseAccount(scanned.origin.origin, scanned.token, expectedWorkspace: '0' * 32);
      await expectLater(receiver.connect(wrong), throwsA(isA<DatabaseSyncError>()));
      expect(receiver.origin, isNull);
      expect(Stores.setting.colorSeed.fetch(), isNot(0xff337799));
      await receiver.connect(scanned);
      expect(receiver.keyId, owner.keyId);
      expect(Stores.setting.colorSeed.fetch(), 0xff337799);
      expect(receiver.lastTransfer?.pushed, 0);
    }, _FixtureTrust(trusted));
  });

  test('two fresh devices, encrypted content, deltas, category replay and deletion', () async {
    await device('a');
    final theme = await ThemePackages.install(fsbtOf('example.amethyst', 'Amethyst'), rootDirectory: SyncThemes.root);
    Stores.setting.appThemePreset.put(theme.preset);
    Stores.setting.colorSeed.put(0xff007369);
    Stores.setting.useBioAuth.put(true);
    Stores.setting.pluginCardPlacements.put({'example.storage': 'inline'});
    Stores.setting.pluginCustomCatalogUrls.put(['https://plugins.example.org/catalog']);
    PluginBackup.touchUpdatedAt();
    Stores.key.put(const PrivateKeyInfo(id: 'key', name: 'synthetic', key: 'fake private value'));
    final jump = seedSshServer(id: 'jump', name: 'Example jump', host: '192.0.2.4', keyId: 'key');
    seedSshServer(id: 'exit', name: 'Example target', host: '192.0.2.6', via: jump.routes.first.nodeId);
    Stores.sudoPassword.set('exit', 'example-only');
    for (var i = 0; i < 76; i++) {
      Stores.snippet.put(Snippet(id: 'item-$i', name: 'Item $i', script: 'example $i'));
    }
    final image = File('${Paths.doc}/picture.png');
    final expected = List.generate(800000, (i) => i % 248);
    await image.writeAsBytes(expected);
    Stores.setting.appCustomBackgroundPath.put(image.path);
    expect((await run()).pushed, greaterThan(76));
    expect((await run()).pushed, 0);
    final remote = DatabaseRemote(account);
    await remote.connect();
    final json = jsonEncode(await remote.page(0));
    expect(json, isNot(contains('fake private value')));
    remote.close();

    await device('b');
    await image.delete();
    await run(settings: false, secrets: false);
    expect(Stores.snippet.fetch().length, 76);
    expect(Stores.setting.pluginCardPlacements.fetch(), {'example.storage': 'inline'});
    expect(Stores.setting.pluginCustomCatalogUrls.fetch(), ['https://plugins.example.org/catalog']);
    expect(Stores.key.fetchOneRaw('key')?.key, 'fake private value');
    final node = Stores.server.fetchOneRaw('exit')!.routes.first.nodeId;
    expect(Stores.node.fetchOneRaw(node)?.via, jump.routes.first.nodeId);
    expect(Stores.setting.colorSeed.fetch(), isNot(0xff007369));
    await run(secrets: false);
    expect(Stores.setting.colorSeed.fetch(), 0xff007369);
    expect(Stores.setting.useBioAuth.fetch(), isFalse);
    expect(Stores.setting.appThemePackage.fetch(), theme.installationId);
    expect(ThemePackages.installed(theme.installationId, rootDirectory: SyncThemes.root)?.name, 'Amethyst');
    final copy = Stores.setting.appCustomBackgroundPath.fetch();
    expect(copy, isNot(image.path));
    expect(await File(copy).readAsBytes(), expected);
    expect(Stores.sudoPassword.get<String>('exit'), isNull);
    await run();
    expect(Stores.sudoPassword.get<String>('exit'), 'example-only');
    Stores.snippet.delete(Stores.snippet.fetchOneRaw('item-24')!);
    Stores.setting.colorSeed.put(0xff284dff);
    final delta = await run();
    expect(delta.pushed, 2);
    await device('c');
    await run();
    expect(Stores.snippet.fetchOneRaw('item-24'), isNull);
    expect(Stores.snippet.fetch().length, 75);
    expect(Stores.setting.colorSeed.fetch(), 0xff284dff);
    expect((await run()).pushed, 0);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('database credentials stay local and a changed password opens on a new device', () async {
    await device('setup');
    final service = DatabaseSync();
    Stores.setting.timeout.put(42);
    await service.connect(account);
    expect(service.origin, account.origin.origin);
    expect(jsonEncode(Stores.syncRemote.getAllMap()), isNot(contains(account.token)));
    expect(jsonEncode(Stores.setting.getAllMap()), isNot(contains(account.origin.origin)));
    await SyncKeyring.passwordChanged('backup-only-test');
    await SecureStoreProps.bakPwd.write('new-test-password', limited: false);
    await DatabaseSync().checkSaved();
    await device('new');
    await expectLater(DatabaseSync().checkSaved(), throwsA(isA<DatabaseSyncError>()));
    await expectLater(run(), throwsA(isA<SyncPasswordMismatch>()));
    await device('new-pass', password: 'new-test-password');
    await run();
    expect(Stores.setting.timeout.fetch(), 42);
  });

  test('imports a pre-record fleet with references across pages, then sends only changes', () async {
    await device('legacy');
    final gateway = seedSshServer(id: 'jump', host: '192.0.2.1', name: 'Relay');
    final via = gateway.routes.first.nodeId;
    for (var i = 2; i < 43; i++) {
      seedSshServer(id: 'server-$i', name: 'Host $i', host: '192.0.2.$i', via: via, pwd: 'example-$i');
    }
    Stores.setting.set(Stores.setting.timeout.key, 31, updateLastUpdateTsOnSet: false);
    Stores.setting.approvedProxyCommands.put({'test': 'example'});
    // An older file import has populated entity tables but has no per-record log.
    SqliteDb.instance.execute('DELETE FROM sync_record');
    final first = await run();
    expect(first.pushed, greaterThan(96));
    await device('new-install');
    await run();
    expect(Stores.server.fetch(), hasLength(42));
    for (var i = 2; i < 43; i++) {
      final node = Stores.server.fetchOneRaw('server-$i')!.routes.first.nodeId;
      expect(Stores.node.fetchOneRaw(node)!.via, via);
    }
    expect(Stores.setting.timeout.fetch(), 31);
    expect(Stores.setting.approvedProxyCommands.fetch(), isEmpty);
    expect((await run()).pushed, 0);
    Stores.setting.timeout.put(34);
    expect((await run()).pushed, 1);
  });

  test('authentication failures and workspace replacement leave the saved account intact', () async {
    await device('initial');
    Stores.setting.timeout.put(20);
    final service = DatabaseSync();
    await service.connect(account);
    final original = service.keyId;
    await expectLater(
      service.connect(DatabaseAccount(account.origin.origin, 'z' * 48)),
      throwsA(isA<DatabaseSyncError>()),
    );
    expect(service.keyId, original);
    await DatabaseSync().checkSaved();
    final remote = DatabaseRemote(account);
    addTearDown(remote.close);
    await expectLater(remote.connect(expected: '0' * 32), throwsA(isA<DatabaseSyncError>()));
    for (final invalid in ['http://sync.example.org', 'https://user@sync.example.org', 'https://sync.example.org/a']) {
      expect(() => DatabaseAccount(invalid, account.token), throwsFormatException);
    }
  });

  test('wrong password never overwrites the remote or changes the selected channel', () async {
    await device('origin');
    Stores.setting.timeout.put(25);
    final service = DatabaseSync();
    await service.connect(account);
    expect(service.failure, isNull);
    await device('wrong', password: 'other-test-password');
    await PrefProps.webdavSync.set(true);
    Stores.setting.timeout.put(99);
    final other = DatabaseSync();
    await expectLater(other.connect(account), throwsA(isA<SyncPasswordMismatch>()));
    expect(PrefProps.webdavSync.get(), true);
    expect(DatabaseSync.enabled.get(), false);
    await device('reader');
    await run();
    expect(Stores.setting.timeout.fetch(), 25);
  });
}
