import 'dart:io';

import 'package:fl_lib_scan/fl_lib_scan.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// HarmonyOS opens the system scanner. Other platforms keep the in-app
/// camera and its handling of dense server-share codes.
Future<String?> scanServerCode(
  BuildContext context, {
  bool qrOnly = false,
}) async {
  if (Platform.operatingSystem == 'ohos') {
    return const MethodChannel('server_box/scan')
        .invokeMethod<String>('scanQr');
  }
  final result = await BarcodeScannerPage.route.go(
    context,
    args: qrOnly
        ? const BarcodeScannerPageArgs(formats: [BarcodeFormat.qrCode])
        : const BarcodeScannerPageArgs(),
  );
  return result?.text;
}
