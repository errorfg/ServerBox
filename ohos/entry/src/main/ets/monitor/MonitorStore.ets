import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { Snapshot } from './MonitorData';

interface Endpoint {
  nodeId: string;
  addr: string;
  clientId?: string;
  token?: string;
  expiresAt: number;
  certSha256?: string;
}

interface PublishedServer {
  id: string;
  name: string;
  endpoints: Endpoint[];
}

interface Payload {
  v: number;
  servers: PublishedServer[];
}

interface Held {
  id: string;
  nodeId: string;
  endpoint: string;
  expiresAt: number;
  clientId: string;
}

export interface Host extends Held {
  name: string;
  alias: string;
  pinned: boolean;
}

export interface Card {
  wide: boolean;
  mode: string;
  choices?: string[];
  hostId: string;
  route?: string;
  revision: string;
  reading?: Snapshot;
  leader?: string;
  metric?: string;
  online?: number;
}

function key(alias: string): asset.AssetMap {
  const query = new Map<asset.Tag, asset.Value>();
  query.set(asset.Tag.ALIAS, new util.TextEncoder().encodeInto('sb.widget.' + alias));
  return query;
}

export function credential(host: Host): string {
  if (host.alias === '') return '';
  const query = key(host.alias);
  query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
  try {
    const rows = asset.querySync(query);
    if (rows.length === 0) return '';
    return util.TextDecoder.create('utf-8').decodeToString(rows[0].get(asset.Tag.SECRET) as Uint8Array);
  } catch (e) {
    if ((e as BusinessError).code === asset.ErrorCode.NOT_FOUND) return '';
    throw e as Error;
  }
}

function storeSecret(token: string): string {
  const alias = util.generateRandomUUID();
  const record = key(alias);
  record.set(asset.Tag.SECRET, new util.TextEncoder().encodeInto(token));
  record.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
  asset.addSync(record);
  return alias;
}

function discard(alias: string): void {
  if (alias === '') return;
  try {
    asset.removeSync(key(alias));
  } catch (_) {
    // This alias no longer has a reference in the published registry.
  }
}

// Flutter and the form extension can have separate processes. Rename complete
// files into place so a cold start never consumes a partial server list.
export class MonitorStore {
  private root: string;

  constructor(filesDir: string) {
    this.root = filesDir + '/monitor-cards/';
    if (!fs.accessSync(this.root)) fs.mkdirSync(this.root, true);
  }

  private save(name: string, data: string): void {
    const path = this.root + name;
    const tmp = path + '.' + util.generateRandomUUID();
    const file = fs.openSync(tmp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
    try {
      try {
        const bytes = new util.TextEncoder().encodeInto(data);
        const size = fs.writeSync(file.fd, bytes.buffer);
        if (size !== bytes.byteLength) throw new Error('Incomplete write');
      } finally {
        fs.closeSync(file);
      }
      fs.renameSync(tmp, path);
    } catch (e) {
      if (fs.accessSync(tmp)) fs.unlinkSync(tmp);
      throw e as Error;
    }
  }

  hosts(): Host[] {
    const path = this.root + 'hosts.json';
    return fs.accessSync(path) ? JSON.parse(fs.readTextSync(path)) as Host[] : [];
  }

  tokenState(): string {
    const held: Held[] = [];
    for (const host of this.hosts()) {
      if (credential(host) === '') continue;
      held.push({ id: host.id, nodeId: host.nodeId, endpoint: host.endpoint,
        expiresAt: host.expiresAt, clientId: host.clientId });
    }
    return JSON.stringify(held);
  }

  publish(raw: string): boolean {
    const payload = JSON.parse(raw) as Payload;
    if (payload.v !== 1 || !Array.isArray(payload.servers)) throw new Error('Unsupported widget payload');
    const prior = this.hosts();
    const hosts: Host[] = [];
    const created: string[] = [];
    try {
      for (const row of payload.servers) {
        const ep = row.endpoints[0];
        if (!ep || !row.id || !ep.nodeId || !ep.addr) continue;
        const old = prior.filter((h: Host) =>
          h.id === row.id && h.nodeId === ep.nodeId && h.endpoint === ep.addr)[0];
        const host: Host = {
          id: row.id, name: row.name, nodeId: ep.nodeId, endpoint: ep.addr, pinned: !!ep.certSha256,
          alias: old?.alias ?? '', clientId: old?.clientId ?? '', expiresAt: old?.expiresAt ?? 0
        };
        // An opaque publication carries no token. Only the exact same primary
        // Monitor route can inherit a previously stored credential.
        if (ep.token) {
          host.alias = storeSecret(ep.token);
          created.push(host.alias);
          host.clientId = ep.clientId ?? '';
          host.expiresAt = ep.expiresAt;
        }
        hosts.push(host);
      }
      const next = JSON.stringify(hosts);
      if (next === JSON.stringify(prior)) return false;
      this.save('hosts.json', next);
    } catch (e) {
      created.forEach(discard);
      throw e as Error;
    }
    for (const old of prior) {
      if (!hosts.some((h: Host) => h.alias === old.alias)) discard(old.alias);
    }
    return true;
  }

  cardIds(): string[] {
    return fs.listFileSync(this.root).filter((file: string) => /^card-\d+\.json$/.test(file))
      .map((file: string) => file.slice(5, -5));
  }

  private file(id: string): string {
    if (!/^\d+$/.test(id)) throw new Error('Invalid form identifier');
    return 'card-' + id + '.json';
  }

  read(id: string): Card | undefined {
    const path = this.root + this.file(id);
    return fs.accessSync(path) ? JSON.parse(fs.readTextSync(path)) as Card : undefined;
  }

  write(id: string, card: Card): void {
    this.save(this.file(id), JSON.stringify(card));
  }

  remove(id: string): void {
    const path = this.root + this.file(id);
    if (fs.accessSync(path)) fs.unlinkSync(path);
  }
}
