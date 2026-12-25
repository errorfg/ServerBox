import { rcp } from '@kit.RemoteCommunicationKit';
import { aggregate, aggregateHistory, Metrics, peak, Sample, Snapshot, snapshot } from './MonitorData';
import { credential, Host } from './MonitorStore';

// Keep in step with sbm_parser::protocol::PROTOCOL and the iOS widget.
const protocol = '5';
const inFlight = new Map<string, Promise<ResponseData>>();

class ResponseData {
  status: string = 'offline';
  metrics?: Metrics;
  history: Sample[] = [];
}

export class Refresh {
  reading?: Snapshot;
  status: string = 'offline';
  online: number = 0;
  leader: string = '';
  metric: string = '';
}

async function request(host: Host, history: boolean): Promise<ResponseData> {
  const result = new ResponseData();
  // Never weaken trust for a pinned endpoint. The form supports HTTPS with
  // platform trust, including the collector's per-host path prefix.
  if (host.pinned || !/^https:\/\/[^\s/?#@]+(\/[^?#\s]*)?$/i.test(host.endpoint)) {
    result.status = 'unsupported';
    return result;
  }
  const token = credential(host);
  if (!token || (host.expiresAt > 0 && host.expiresAt * 1000 <= Date.now())) {
    result.status = 'auth';
    return result;
  }
  const session = rcp.createSession({
    headers: { 'Authorization': 'Bearer ' + token, 'X-SBM-Protocol': protocol },
    requestConfiguration: { transfer: { autoRedirect: false, timeout: { connectMs: 2500, transferMs: 4000 } } }
  });
  try {
    const base = host.endpoint.replace(/\/+$/, '') + '/api/v1/metrics';
    const response = await session.get(history ? base + '/history?minutes=180&max_points=120' : base);
    if (response.statusCode === 401 || response.statusCode === 403) {
      result.status = 'auth';
      return result;
    }
    if (response.statusCode !== 200) return result;
    if (history) {
      const points = response.toJSON() as Sample[];
      if (Array.isArray(points)) result.history = points.filter((p: Sample) => !!p).slice(-120);
    } else {
      const metrics = response.toJSON() as Metrics;
      if (!metrics || !metrics.memory || !metrics.disk || !metrics.network ||
        !Number.isFinite(metrics.network.rx_bytes) || !Number.isFinite(metrics.network.tx_bytes)) return result;
      result.metrics = metrics;
    }
    result.status = 'ready';
    return result;
  } finally {
    session.close();
  }
}

async function read(host: Host, history: boolean): Promise<ResponseData> {
  // Multiple placed cards often update together. Share only simultaneous
  // requests for the same credential and resource, never a cached ranking.
  const key = host.alias + (history ? '/history' : '/metrics');
  const active = inFlight.get(key);
  if (host.alias && active) return active;
  const work = request(host, history).catch(() => new ResponseData());
  if (host.alias) inFlight.set(key, work);
  try {
    return await work;
  } finally {
    inFlight.delete(key);
  }
}

async function batch(hosts: Host[], history: boolean): Promise<ResponseData[]> {
  const results: ResponseData[] = [];
  let next = 0;
  const worker = async (): Promise<void> => {
    while (next < hosts.length) {
      const index = next++;
      results[index] = await read(hosts[index], history);
    }
  };
  const workers: Promise<void>[] = [];
  for (let i = 0; i < Math.min(6, hosts.length); i++) workers.push(worker());
  await Promise.all(workers);
  return results;
}

export async function loadMonitor(hosts: Host[], mode: string, wide: boolean): Promise<Refresh> {
  const result = new Refresh();
  const current = await batch(hosts, false);
  const online: Host[] = [];
  const rows: Metrics[] = [];
  for (let i = 0; i < current.length; i++) {
    const metrics = current[i].metrics;
    if (!metrics) continue;
    online.push(hosts[i]);
    rows.push(metrics);
  }
  result.online = rows.length;
  if (!rows.length) {
    if (current.length > 0) result.status = current[0].status;
    return result;
  }
  let points: Sample[] = [];
  if (mode === 'all') {
    if (wide) {
      const histories = await batch(online, true);
      points = aggregateHistory(rows, histories.map((item: ResponseData) => item.history));
    }
    result.reading = snapshot(aggregate(rows), points);
  } else {
    let index = 0;
    if (mode === 'peak') {
      const top = peak(rows);
      if (top.index < 0) return result;
      index = top.index;
      result.leader = online[index].id;
      result.metric = top.metric;
    }
    if (wide) points = (await read(online[index], true)).history;
    result.reading = snapshot(rows[index], points);
  }
  result.status = 'ready';
  return result;
}
