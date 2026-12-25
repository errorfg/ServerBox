import { BusinessError } from '@kit.BasicServicesKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { FlutterAbility, FlutterEngine, MethodCall, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import SecureStorage from '../plugins/SecureStorage';

export default class EntryAbility extends FlutterAbility {
  configureFlutterEngine(engine: FlutterEngine): void {
    super.configureFlutterEngine(engine);
    GeneratedPluginRegistrant.registerWith(engine);
    engine.getPlugins()?.add(new SecureStorage());
    const channel = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), 'server_box/scan');
    channel.setMethodCallHandler({
      onMethodCall: (call: MethodCall, result: MethodResult): void => {
        if (call.method !== 'scanQr') {
          result.notImplemented();
          return;
        }
        scanBarcode.startScanForResult(this.context, { scanTypes: [scanCore.ScanType.QR_CODE] })
          .then((scan: scanBarcode.ScanResult) => result.success(scan.originalValue))
          .catch((error: BusinessError) => {
            if (error.code === scanCore.ScanErrorCode.SCAN_SERVICE_CANCELED) {
              result.success(null);
            } else {
              result.error('scan', 'Scan Kit error ' + error.code, null);
            }
          });
      }
    });
  }
}
