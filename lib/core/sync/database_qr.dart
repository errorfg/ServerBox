import 'dart:convert';
import 'dart:typed_data';

import 'package:fl_lib/fl_lib.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:image/image.dart' as img;
import 'package:server_box/core/sync/database_remote.dart';
import 'package:zxing_lib/common.dart';
import 'package:zxing_lib/qrcode.dart';
import 'package:zxing_lib/zxing.dart';

/// The database access credential is portable. The password that unlocks
/// backups, the backup keys, preferences and server records stay out of the code.
abstract final class DatabaseQr {
  static const prefix = 'SBSYNC1:';
  static const _format = 'serverbox.sync/1';
  static final _workspace = RegExp(r'^[0-9a-f]{32}$');
  // QR version 40, byte mode, M error correction.
  static const capacity = 2331;

  static bool recognizes(String text) => text.startsWith(prefix) && text.length <= capacity;

  static Future<String> encode(DatabaseAccount account, String backupPassword) async {
    final workspace = account.expectedWorkspace;
    if (workspace == null ||
        !_workspace.hasMatch(workspace) ||
        account.origin.scheme != 'https' ||
        backupPassword.isEmpty) {
      throw const FormatException('No portable connection');
    }
    final payload = utf8.encode(
      jsonEncode({'format': _format, 'origin': account.origin.origin, 'access': account.token, 'workspace': workspace}),
    );
    if (payload.length > capacity) throw const DatabaseQrTooLarge();
    final armor = await AgeCryptor.encrypt(payload, backupPassword);
    // Put the existing age envelope on one line for scanners that trim or
    // split line breaks. Its base64 body decodes to a binary age file.
    final body = const LineSplitter().convert(armor).where((line) => !line.startsWith('-----')).join();
    final code = '$prefix$body';
    if (code.length > capacity) throw const DatabaseQrTooLarge();
    return code;
  }

  static Future<DatabaseAccount> decode(String text, String backupPassword) async {
    const invalid = FormatException('Invalid ServerBox sync code');
    if (!recognizes(text) || backupPassword.isEmpty) throw invalid;
    try {
      final sealed = base64Decode(text.substring(prefix.length));
      if (sealed.length < AgeCryptor.binaryHeader.length ||
          !latin1.decode(sealed).startsWith(AgeCryptor.binaryHeader)) {
        throw invalid;
      }
      final bytes = await AgeCryptor.decrypt(sealed, backupPassword);
      final value = jsonDecode(utf8.decode(bytes));
      if (value case {
        'format': _format,
        'origin': final String origin,
        'access': final String access,
        'workspace': final String workspace,
      }) {
        final account = DatabaseAccount(origin, access, expectedWorkspace: workspace);
        if (account.origin.scheme == 'https' && origin == account.origin.origin && _workspace.hasMatch(workspace)) {
          return account;
        }
      }
      throw invalid;
    } on WrongPasswordException {
      rethrow;
    } catch (_) {
      // Do not propagate a decoder exception containing scanned input.
      throw invalid;
    }
  }

  static Future<String?> fromImage(Uint8List bytes) async {
    if (bytes.isEmpty || bytes.length > 16 * 1024 * 1024) return null;
    return compute(_readImage, bytes);
  }

  static String? _readImage(Uint8List bytes) {
    try {
      final decoder = img.findDecoderForData(bytes);
      if (decoder == null) return null;
      final info = decoder.startDecode(bytes);
      if (info == null || info.width * info.height > 24 * 1024 * 1024) return null;
      final frame = decoder.decodeFrame(0);
      if (frame == null) return null;

      // Camera decoders assume a four-byte stride. Files can be RGB, grayscale,
      // palette-indexed or transparent. Composite onto white before scanning.
      final pixels = frame.convert(format: img.Format.uint8, numChannels: 4).toUint8List();
      final gray = Uint8List(frame.width * frame.height);
      for (int i = 0, j = 0; i < gray.length; i++, j += 4) {
        final y = (pixels[j] + 2 * pixels[j + 1] + pixels[j + 2]) >> 2;
        gray[i] = 255 - (255 - y) * pixels[j + 3] ~/ 255;
      }
      final source = RGBLuminanceSource.orig(frame.width, frame.height, gray);
      final reader = QRCodeReader();
      for (final binarizer in [HybridBinarizer(source), GlobalHistogramBinarizer(source)]) {
        try {
          final result = reader.decode(BinaryBitmap(binarizer), const DecodeHint(tryHarder: true));
          if (recognizes(result.text)) return result.text;
        } on ReaderException {
          continue;
        }
      }
    } catch (_) {
      // Malformed or unsupported files must not expose their bytes in errors.
    }
    return null;
  }
}

final class DatabaseQrTooLarge implements Exception {
  const DatabaseQrTooLarge();
}
