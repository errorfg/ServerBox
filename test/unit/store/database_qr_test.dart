import 'dart:convert';
import 'dart:ui' as ui;

import 'package:fl_lib/fl_lib.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:server_box/core/sync/database.dart';
import 'package:server_box/core/sync/database_qr.dart';
import 'package:server_box/core/sync/database_remote.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const origin = 'https://sync.example.org';
  final workspace = 'a' * 32;
  final account = DatabaseAccount(origin, 'a short password 茶', expectedWorkspace: workspace);
  const unlock = 'test backup passphrase';

  test('shares the saved connection and never the current draft', () async {
    SharedPreferences.setMockInitialValues({});
    await PrefStore.shared.init();
    FlutterSecureStorage.setMockInitialValues({
      'sb_record_server_v1': jsonEncode({'origin': origin, 'workspace': workspace, 'token': account.token}),
    });
    await const DatabaseDraft('https://draft.example.org', 'other', {}).save();
    final service = DatabaseSync();
    await expectLater(service.accountForSharing(), throwsA(isA<DatabaseSyncError>()));
    await DatabaseSync.enabled.set(true);
    final exported = await service.accountForSharing();
    expect(exported.origin.origin, origin);
    expect(exported.expectedWorkspace, workspace);
    expect(exported.token, account.token);
    await DatabaseSync.enabled.set(false);
  });

  test('wrong password, malformed code and unbound connections are rejected', () async {
    final text = await DatabaseQr.encode(account, unlock);
    for (final hidden in [account.token, unlock, origin, workspace]) {
      expect(text.contains(hidden), isFalse);
    }
    await expectLater(DatabaseQr.decode(text, 'wrong'), throwsA(isA<WrongPasswordException>()));
    for (final invalid in ['https://example.com', 'SBSYNC2:AA', 'SBSYNC1:not-valid', 'SBSYNC1:${'A' * 2500}']) {
      await expectLater(DatabaseQr.decode(invalid, unlock), throwsFormatException);
    }
    await expectLater(DatabaseQr.encode(DatabaseAccount(origin, 'x'), unlock), throwsFormatException);
    await expectLater(
      DatabaseQr.encode(DatabaseAccount('http://127.0.0.1', 'x', expectedWorkspace: workspace), unlock),
      throwsFormatException,
    );
    await expectLater(
      DatabaseQr.encode(DatabaseAccount(origin, 'x' * 4096, expectedWorkspace: workspace), unlock),
      throwsA(isA<DatabaseQrTooLarge>()),
    );
  });

  testWidgets('a rendered sync QR is readable from pixels with just the backup password', (tester) async {
    final text = await tester.runAsync(() => DatabaseQr.encode(account, unlock));
    final boundary = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: RepaintBoundary(
            key: boundary,
            child: SizedBox(width: 304, child: QrView(data: text!)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final render = boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final result = await tester.runAsync(() async {
      final image = await render.toImage(pixelRatio: 3);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final scan = await DatabaseQr.fromImage(bytes!.buffer.asUint8List());
      expect(scan, text);
      final pixels = img.decodePng(bytes.buffer.asUint8List())!;
      final rgb = img.copyResize(pixels, width: 420, interpolation: img.Interpolation.average).convert(numChannels: 3);
      final screen = img.Image(width: 1920, height: 1080);
      img.fill(screen, color: img.ColorRgb8(30, 38, 49));
      img.compositeImage(screen, rgb, dstX: 1130, dstY: 160);
      final samples = {
        'RGB PNG': img.encodePng(rgb),
        'JPEG': img.encodeJpg(rgb, quality: 82),
        'grayscale PNG': img.encodePng(rgb.convert(numChannels: 1)),
        'desktop screenshot': img.encodePng(screen),
        'compressed screenshot': img.encodeJpg(screen, quality: 80),
      };
      final failures = <String>[];
      for (final sample in samples.entries) {
        if (await DatabaseQr.fromImage(sample.value) != text) failures.add(sample.key);
      }
      expect(failures, isEmpty);
      return DatabaseQr.decode(scan!, unlock);
    });
    expect(result?.origin.origin, origin);
    expect(result?.expectedWorkspace, workspace);
    expect(result?.token, account.token);
  });
}
