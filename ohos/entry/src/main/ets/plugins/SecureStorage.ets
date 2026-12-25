import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

// flutter_secure_storage's default channel. Keep the database key and
// credentials in the device's Asset Store, independent of app preferences.
export default class SecureStorage implements FlutterPlugin {
  private channel: MethodChannel | null = null;

  getUniqueClassName(): string {
    return 'ServerBoxSecureStorage';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'plugins.it_nomads.com/flutter_secure_storage');
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  async onMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      switch (call.method) {
        case 'read':
          result.success(await this.read(call.argument('key') as string));
          break;
        case 'containsKey':
          result.success((await this.read(call.argument('key') as string)) !== null);
          break;
        case 'write':
          await this.write(call.argument('key') as string, call.argument('value') as string);
          result.success(null);
          break;
        case 'delete':
          await this.remove(call.argument('key') as string);
          result.success(null);
          break;
        case 'deleteAll':
          for (const key of await this.keys()) await this.remove(key);
          result.success(null);
          break;
        case 'readAll':
          result.success(await this.readAll());
          break;
        default:
          result.notImplemented();
      }
    } catch (error) {
      // A locked or unavailable vault must never look like an absent key.
      result.error('asset_store', 'Asset Store error ' + (error as BusinessError).code, null);
    }
  }

  private scope(): asset.AssetMap {
    const query = new Map<asset.Tag, asset.Value>();
    query.set(asset.Tag.DATA_LABEL_CRITICAL_1, new util.TextEncoder().encodeInto('ServerBox'));
    return query;
  }

  private forKey(key: string): asset.AssetMap {
    if (!key) throw new Error('Missing asset key');
    const query = this.scope();
    query.set(asset.Tag.ALIAS, new util.TextEncoder().encodeInto(key));
    return query;
  }

  private async write(key: string, value: string): Promise<void> {
    const record = this.forKey(key);
    // Asset Store disallows zero-length secrets. Prefix every value so empty
    // strings also survive a round trip and remain distinct from missing keys.
    record.set(asset.Tag.SECRET, new util.TextEncoder().encodeInto('1' + value));
    record.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    record.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    await asset.add(record);
  }

  private async query(filter: asset.AssetMap): Promise<asset.AssetMap[]> {
    try {
      return await asset.query(filter);
    } catch (error) {
      if ((error as BusinessError).code === asset.ErrorCode.NOT_FOUND) return [];
      throw error as Error;
    }
  }

  private async read(key: string): Promise<string | null> {
    const filter = this.forKey(key);
    filter.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    const items = await this.query(filter);
    if (items.length === 0) return null;
    const bytes = items[0].get(asset.Tag.SECRET) as Uint8Array;
    const data = util.TextDecoder.create('utf-8').decodeToString(bytes);
    if (!data.startsWith('1')) throw new Error('Invalid asset');
    return data.substring(1);
  }

  private async keys(): Promise<string[]> {
    const filter = this.scope();
    filter.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ATTRIBUTES);
    const names: string[] = [];
    for (const item of await this.query(filter)) {
      const key = util.TextDecoder.create('utf-8').decodeToString(item.get(asset.Tag.ALIAS) as Uint8Array);
      names.push(key);
    }
    return names;
  }

  private async readAll(): Promise<Map<string, string>> {
    const values = new Map<string, string>();
    for (const key of await this.keys()) {
      const value = await this.read(key);
      if (value !== null) values.set(key, value);
    }
    return values;
  }

  private async remove(key: string): Promise<void> {
    // remove() rejects data labels. Never forward an empty filter: that
    // would remove the whole app's vault, including the database key.
    if (!key) throw new Error('Missing asset key');
    const filter = new Map<asset.Tag, asset.Value>();
    filter.set(asset.Tag.ALIAS, new util.TextEncoder().encodeInto(key));
    try {
      await asset.remove(filter);
    } catch (error) {
      if ((error as BusinessError).code !== asset.ErrorCode.NOT_FOUND) throw error as Error;
    }
  }
}
