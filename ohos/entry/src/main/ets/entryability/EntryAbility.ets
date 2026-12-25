import { BusinessError } from '@kit.BasicServicesKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { FlutterAbility, FlutterEngine, MethodCall, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import SecureStorage from '../plugins/SecureStorage';
import { CardUpdates } from '../monitor/CardUpdates';
import { MonitorStore } from '../monitor/MonitorStore';

export default class EntryAbility extends FlutterAbility {
  configureFlutterEngine(engine: FlutterEngine): void {
    super.configureFlutterEngine(engine);
    GeneratedPluginRegistrant.registerWith(engine);
    engine.getPlugins()?.add(new SecureStorage());
    const widgets = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), 'tech.lolli.toolbox/main_chan');
    widgets.setMethodCallHandler({
      onMethodCall: (call: MethodCall, result: MethodResult): void => {
        try {
          const store = new MonitorStore(this.context.filesDir);
          if (call.method === 'widgetTokenState') {
            result.success(store.tokenState());
          } else if (call.method === 'publishWidgetServers') {
            const changed = store.publish(call.args as string);
            if (changed) {
              try {
                new CardUpdates(store).refreshPlaced();
              } catch (_) {
                result.error('WIDGET_REFRESH', 'Monitor cards could not refresh', true);
                return;
              }
            }
            result.success(true);
          } else if (call.method === 'updateHomeWidget') {
            new CardUpdates(store).refreshPlaced();
            result.success(null);
          } else {
            result.notImplemented();
          }
        } catch (_) {
          result.error('widget_store', 'Could not access Monitor card data', null);
        }
      }
    });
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
