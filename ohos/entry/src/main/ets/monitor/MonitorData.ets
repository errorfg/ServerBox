// Only these display fields cross the form boundary.
export class Snapshot {
  cpu: string = '—';
  memory: string = '—';
  disk: string = '—';
  network: string = '—';
  cpuPath: string = '';
  memoryPath: string = '';
  diskPath: string = '';
  rxPath: string = '';
  txPath: string = '';
  time: string = '';
}

export interface Usage {
  usage_percent?: number;
  used: number;
  total: number;
}

export interface Network {
  rx_bytes: number;
  tx_bytes: number;
}

export interface Metrics {
  cpu_usage?: number;
  cpu_cores?: Object[];
  memory: Usage;
  disk: Usage;
  network: Network;
  timestamp?: string;
}

export interface Sample {
  timestamp?: string;
  cpu: number;
  memory: number;
  disk: number;
  net_rx_speed: number;
  net_tx_speed: number;
}

// Match ServerOverview's used/total calculation. Weight CPU by logical
// cores instead of giving every machine the same weight. Unknown capacity
// contributes to neither side of a ratio.
class Ratio {
  used: number = 0;
  total: number = 0;

  add(used: number, total: number): void {
    if (!Number.isFinite(used) || !Number.isFinite(total) || total <= 0) return;
    this.used += used;
    this.total += total;
  }

  addPercent(value: number, capacity: number): void {
    this.add(value * capacity / 100, capacity);
  }

  percent(): number {
    return this.total > 0 ? this.used * 100 / this.total : Number.NaN;
  }

  usage(): Usage {
    return { used: this.used, total: this.total, usage_percent: this.percent() };
  }
}

class Totals {
  cpu: Ratio = new Ratio();
  memory: Ratio = new Ratio();
  disk: Ratio = new Ratio();
  rx: number = 0;
  tx: number = 0;
}

export function aggregate(rows: Metrics[]): Metrics {
  const sum = new Totals();
  let latest = 0;
  for (const row of rows) {
    sum.cpu.addPercent(row.cpu_usage ?? Number.NaN, row.cpu_cores?.length ?? 0);
    sum.memory.add(row.memory.used, row.memory.total);
    sum.disk.add(row.disk.used, row.disk.total);
    sum.rx += row.network.rx_bytes;
    sum.tx += row.network.tx_bytes;
    const time = Date.parse(row.timestamp ?? '');
    if (time > latest) latest = time;
  }
  return { cpu_usage: sum.cpu.percent(), memory: sum.memory.usage(), disk: sum.disk.usage(),
    network: { rx_bytes: sum.rx, tx_bytes: sum.tx }, timestamp: new Date(latest || Date.now()).toISOString() };
}

// The Monitor groups the requested three hours into 120 UTC buckets. Join
// by bucket rather than array index: hosts can have different gaps.
export function aggregateHistory(rows: Metrics[], histories: Sample[][]): Sample[] {
  const buckets = new Map<number, Totals>();
  let latest = 0;
  for (let i = 0; i < rows.length; i++) {
    const row = rows[i];
    for (const sample of histories[i]) {
      const timestamp = Date.parse(sample.timestamp ?? '');
      if (!Number.isFinite(timestamp)) continue;
      const key = Math.floor(timestamp / 90000);
      const sum = buckets.get(key) ?? new Totals();
      sum.cpu.addPercent(sample.cpu, row.cpu_cores?.length ?? 0);
      sum.memory.addPercent(sample.memory, row.memory.total);
      sum.disk.addPercent(sample.disk, row.disk.total);
      sum.rx += sample.net_rx_speed;
      sum.tx += sample.net_tx_speed;
      buckets.set(key, sum);
      latest = Math.max(latest, key);
    }
  }
  if (buckets.size === 0) return [];
  const data: Sample[] = [];
  for (let key = latest - 119; key <= latest; key++) {
    const bucket = buckets.get(key);
    if (!bucket && data.length === 0) continue;
    data.push({ cpu: bucket?.cpu.percent() ?? Number.NaN, memory: bucket?.memory.percent() ?? Number.NaN,
      disk: bucket?.disk.percent() ?? Number.NaN, net_rx_speed: bucket?.rx ?? Number.NaN,
      net_tx_speed: bucket?.tx ?? Number.NaN });
  }
  return data;
}

export interface Peak {
  index: number;
  metric: string;
}

export function peak(rows: Metrics[]): Peak {
  const result: Peak = { index: -1, metric: '' };
  let highest = -1;
  const names = ['cpu', 'memory', 'disk'];
  for (let i = 0; i < rows.length; i++) {
    const row = rows[i];
    const values = [row.cpu_usage, row.memory.usage_percent, row.disk.usage_percent];
    for (let n = 0; n < values.length; n++) {
      const value = values[n];
      if (value !== undefined && Number.isFinite(value) && value > highest) {
        highest = value;
        result.index = i;
        result.metric = names[n];
      }
    }
  }
  return result;
}

function percent(value?: number): string {
  return typeof value === 'number' && Number.isFinite(value) ? Math.round(value) + '%' : '—';
}

function bytes(value: number): string {
  if (!Number.isFinite(value) || value < 0) return '—';
  const units = ['B', 'K', 'M', 'G', 'T', 'P'];
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return value.toFixed(unit > 0 && value < 10 ? 1 : 0) + units[unit];
}

// Shape's viewport is 120 x 20. Leave one unit for the stroke on each side.
function line(values: number[], maximum: number): string {
  if (values.length < 2) return '';
  let path = '';
  let move = true;
  for (let i = 0; i < values.length; i++) {
    const value = values[i];
    if (!Number.isFinite(value)) {
      move = true;
      continue;
    }
    const x = 1 + 118 * i / (values.length - 1);
    const y = 19 - 18 * Math.min(1, Math.max(0, value / maximum));
    path += (move ? 'M' : 'L') + x.toFixed(1) + ' ' + y.toFixed(1);
    move = false;
  }
  return path;
}

export function snapshot(metrics: Metrics, history: Sample[]): Snapshot {
  const data = new Snapshot();
  data.cpu = percent(metrics.cpu_usage);
  data.memory = percent(metrics.memory.usage_percent);
  data.disk = percent(metrics.disk.usage_percent);
  data.network = '↓' + bytes(metrics.network.rx_bytes) + ' ↑' + bytes(metrics.network.tx_bytes);
  const sample = Date.parse(metrics.timestamp ?? '');
  const date = new Date(Number.isFinite(sample) ? sample : Date.now());
  data.time = (date.getMonth() + 1) + '/' + date.getDate() + ' ' +
    date.getHours().toString().padStart(2, '0') + ':' + date.getMinutes().toString().padStart(2, '0');

  const tail = history.slice(-120);
  data.cpuPath = line(tail.map((p: Sample) => p.cpu), 100);
  data.memoryPath = line(tail.map((p: Sample) => p.memory), 100);
  data.diskPath = line(tail.map((p: Sample) => p.disk), 100);
  const rx = tail.map((p: Sample) => p.net_rx_speed);
  const tx = tail.map((p: Sample) => p.net_tx_speed);
  let peak = 1;
  for (const rate of rx.concat(tx)) {
    if (Number.isFinite(rate)) peak = Math.max(peak, rate);
  }
  data.rxPath = line(rx, peak);
  data.txPath = line(tx, peak);
  return data;
}
