// Run with Node and the OpenHarmony SDK's TypeScript compiler. Exercise the
// same ArkTS as the form extension, substituting just the platform boundaries.
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const ts = require(path.resolve(process.argv[2], 'ets/build-tools/ets-loader/node_modules/typescript'));
const source = path.resolve(__dirname, '../entry/src/main/ets/monitor');
const files = fs.mkdtempSync(path.join(os.tmpdir(), 'monitor-form-'));
const secrets = new Map();
const views = new Map();
const requests = [];
let response;
let failedWrite = false;
const alias = record => new TextDecoder().decode(record.get('alias'));
const mocks = {
  '@kit.ArkTS': { util: { generateRandomUUID: randomUUID,
    TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text); } },
    TextDecoder: { create: () => ({
    decodeToString: bytes => new TextDecoder().decode(bytes),
  }) } } },
  '@kit.CoreFileKit': { fileIo: {
    mkdirSync: name => fs.mkdirSync(name, { recursive: true }),
    accessSync: fs.existsSync, readTextSync: p => fs.readFileSync(p, 'utf8'),
    listFileSync: fs.readdirSync, renameSync: fs.renameSync, unlinkSync: fs.unlinkSync,
    OpenMode: {}, openSync: p => ({ fd: fs.openSync(p, 'wx') }),
    writeSync: (fd, bytes) => fs.writeSync(fd, new Uint8Array(bytes)), closeSync: f => fs.closeSync(f.fd),
  } },
  '@kit.AssetStoreKit': { asset: {
    Tag: { ALIAS: 'alias', SECRET: 'secret' }, ReturnType: {}, Accessibility: {}, ErrorCode: { NOT_FOUND: 1 },
    addSync(record) {
      if (failedWrite) throw Error('locked');
      secrets.set(alias(record), record);
    },
    querySync: query => secrets.has(alias(query)) ? [secrets.get(alias(query))] : [],
    removeSync: query => secrets.delete(alias(query)),
  } },
  '@kit.FormKit': {
    FormExtensionAbility: class { context = { filesDir: files }; },
    formInfo: { FormParam: { IDENTITY_KEY: 'id', NAME_KEY: 'name', DIMENSION_KEY: 'size' },
      FormDimension: { Dimension_2_4: 3 } },
    formBindingData: { createFormBindingData: view => JSON.parse(JSON.stringify(view)) },
    formProvider: { updateForm: async (id, view) => views.set(id, view) } },
  '@kit.RemoteCommunicationKit': { rcp: { createSession(options) {
    assert.equal(options.requestConfiguration.transfer.autoRedirect, false);
    assert.equal(options.headers['X-SBM-Protocol'], '5');
    return { get: async url => {
      requests.push([url, options.headers.Authorization]);
      return response(url);
    }, close() {} };
  } } },
};

function load(name) {
  if (!mocks[name]) {
    assert.match(name, /^\.\/[A-Za-z]+$/);
    const code = fs.readFileSync(path.join(source, name + '.ets'), 'utf8');
    const { outputText } = ts.transpileModule(code, {
      compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS },
    });
    const exports = {};
    new Function('exports', 'require', outputText)(exports, load);
    mocks[name] = exports;
  }
  return mocks[name];
}

const { MonitorStore } = load('./MonitorStore');
const { CardUpdates } = load('./CardUpdates');
const { snapshot } = load('./MonitorData');
const store = new MonitorStore(files);
const cards = new CardUpdates(store);
const server = (id, token, addr = 'https://monitor.example.org/ssh-monitor/hosts/' + id) => ({
  name: 'Server ' + id, id, endpoints: [{ addr, nodeId: 'node-' + id, token, clientId: 'widget3:' + id, expiresAt: 4102444800 }],
});
const publish = (...rows) => store.publish(JSON.stringify({ v: 1, servers: rows }));
const metrics = { cpu_usage: 20, cpu_cores: [{}, {}], memory: { usage_percent: 70, used: 7, total: 10 },
  disk: { usage_percent: 40, used: 40, total: 100 }, network: { rx_bytes: 2048, tx_bytes: 512 },
  timestamp: '2025-03-04T12:00:00Z' };
const other = { ...metrics, cpu_usage: 60, cpu_cores: Array(6).fill({}),
  memory: { usage_percent: 10, used: 3, total: 30 }, disk: { usage_percent: 90, used: 360, total: 400 } };
const point = { cpu: 10, memory: 20, disk: 30, net_rx_speed: 100, net_tx_speed: 200 };
const ok = data => ({ statusCode: 200, toJSON: () => data });
const normal = url => url.includes('/history') ? ok([point, point]) : ok(url.includes('/hosts/b/') ? other : metrics);
const wait = () => new Promise(resolve => setImmediate(resolve));
test.beforeEach(() => {
  store.cardIds().forEach(id => store.remove(id));
  views.clear();
  response = normal;
  requests.length = 0;
  publish(server('a', 'demo-a'), server('b', 'demo-b'));
});
test.after(() => fs.rmSync(files, { recursive: true, force: true }));

test('both form profiles dispatch placement, selection, update and removal', async () => {
  const Form = load('./MonitorForm').default;
  const form = new Form();
  const profiles = require('../entry/src/main/resources/base/profile/monitor_forms.json').forms;
  assert.deepEqual(profiles.map(p => p.name), ['MonitorStatus', 'MonitorPeak']);
  for (const profile of profiles) assert.deepEqual(profile.supportDimensions, ['2*2', '2*4']);
  const fixed = form.onAddForm({ parameters: { id: '41', size: 2, name: profiles[0].name } });
  assert.equal(fixed.status, 'choose');
  const top = form.onAddForm({ parameters: { id: '42', size: 3, name: profiles[1].name } });
  assert.equal(top.mode, 'peak');
  assert.equal(top.wide, true);
  form.onFormEvent('41', JSON.stringify({ action: 'select', choice: '1' }));
  await wait();
  assert.equal(views.get('41').title, 'Server b');
  assert.equal(views.get('42').metric, 'disk');
  form.onUpdateForm('41');
  await wait();
  assert.equal(views.get('41').title, 'Server b');
  form.onRemoveForm('41');
  assert.deepEqual(store.cardIds(), ['42']);
});

test('only endpoint-bound widget credentials survive an opaque publication', () => {
  assert.equal(secrets.size, 2);
  assert.equal(publish(server('a'), server('b')), false);
  assert.equal(JSON.parse(store.tokenState()).length, 2);
  assert.doesNotMatch(store.tokenState(), /demo-/);
  assert.doesNotMatch(JSON.stringify(store.hosts()), /demo-/);
  failedWrite = true;
  assert.throws(() => publish(server('a', 'demo-new')));
  failedWrite = false;
  assert.equal(JSON.parse(store.tokenState()).length, 2);
  publish(server('a', undefined, 'https://new.example.org'));
  assert.equal(store.tokenState(), '[]');
  assert.equal(secrets.size, 0);
});

test('choose at placement, keep a stable selection through reorder, and reselect on removal', async () => {
  const first = cards.add('1', false, false);
  assert.deepEqual(first.choices, ['Server a', 'Server b']);
  assert.equal(requests.length, 0);
  await cards.refresh('1', 'select', 0);
  assert.equal(requests.length, 1);
  assert.deepEqual(requests[0], ['https://monitor.example.org/ssh-monitor/hosts/a/api/v1/metrics', 'Bearer demo-a']);
  cards.add('2', true, false);
  await cards.refresh('2', 'select', 1);
  assert.deepEqual(requests.at(-1), ['https://monitor.example.org/ssh-monitor/hosts/b/api/v1/metrics/history?minutes=180&max_points=120', 'Bearer demo-b']);
  assert.equal(views.get('1').title, 'Server a');
  assert.equal(views.get('2').title, 'Server b');
  assert.notEqual(views.get('2').data.rxPath, views.get('2').data.txPath);
  assert.doesNotMatch(JSON.stringify(views.get('2')), /demo-|https:|widget3:|node-/);
  assert.equal(new MonitorStore(files).read('2').hostId, 'b');
  publish(server('b'), server('a'));
  await cards.refresh('2');
  assert.equal(views.get('2').title, 'Server b');
  publish(server('a'));
  await cards.refresh('2');
  assert.equal(views.get('2').status, 'choose');
  assert.equal(views.get('2').data.time, '');
});

test('offline keeps the last sample, switching hosts clears it, failed history keeps current metrics', async () => {
  cards.add('2', true, false);
  await cards.refresh('2', 'select', 0);
  response = () => { throw Error('offline'); };
  await cards.refresh('2');
  assert.equal(views.get('2').status, 'offline');
  assert.equal(views.get('2').data.memory, '70%');
  await cards.refresh('2', 'configure');
  await cards.refresh('2', 'select', 1);
  assert.equal(views.get('2').data.memory, '—');
  response = url => url.includes('/history') ? Promise.reject(Error('no history')) : ok(metrics);
  await cards.refresh('2');
  assert.equal(views.get('2').data.cpuPath, '');
  assert.equal(views.get('2').data.cpu, '20%');
  assert.equal(snapshot(metrics, Array(300).fill(point)).cpuPath.split('L').length, 120);
});

test('late replies cannot switch back or recreate a deleted card', async () => {
  let resume;
  cards.add('1', false, false);
  response = () => new Promise(resolve => { resume = resolve; });
  const late = cards.refresh('1', 'select', 0);
  await wait();
  response = normal;
  await cards.refresh('1', 'configure');
  await cards.refresh('1', 'select', 1);
  resume(ok(metrics));
  await late;
  assert.equal(views.get('1').title, 'Server b');
  response = () => new Promise(resolve => { resume = resolve; });
  const pending = cards.refresh('1');
  await wait();
  store.remove('1');
  resume(ok(metrics));
  await pending;
  assert.deepEqual(store.cardIds(), []);
});

test('unsupported or expired routes do not send credentials, removing all servers clears views', async () => {
  const expired = server('a', 'demo-a');
  expired.endpoints[0].expiresAt = 1;
  publish(expired);
  cards.add('2', false, false);
  await cards.refresh('2', 'select', 0);
  assert.equal(views.get('2').status, 'auth');
  publish(server('a', 'demo-a', 'http://plain.example.org'));
  await cards.refresh('2');
  assert.equal(views.get('2').status, 'unsupported');
  assert.equal(requests.length, 0);
  publish();
  await cards.refresh('2');
  assert.equal(views.get('2').status, 'empty');
  assert.equal(views.get('2').data.time, '');
  assert.equal(secrets.size, 0);
});

test('all weights by cores and capacity, sums traffic and removes unavailable hosts', async () => {
  cards.add('3', false, false);
  await cards.refresh('3', 'all');
  const first = views.get('3');
  assert.equal(first.mode, 'all');
  assert.equal(first.data.cpu, '50%');
  assert.equal(first.data.memory, '25%');
  assert.equal(first.data.disk, '80%');
  assert.equal(first.data.network, '↓4.0K ↑1.0K');
  assert.equal(first.cardIndex, '2/2');
  response = url => url.includes('/hosts/b/') ? { statusCode: 503 } : normal(url);
  await cards.refresh('3');
  assert.equal(views.get('3').data.cpu, '20%');
  assert.equal(views.get('3').cardIndex, '1/2');
  response = () => { throw Error('offline'); };
  await cards.refresh('3');
  assert.equal(views.get('3').cardIndex, '0/2');
  assert.equal(views.get('3').status, 'offline');
  assert.equal(views.get('3').data.cpu, '20%');
});

test('wide summary aligns partial histories by Monitor time buckets', async () => {
  const { aggregateHistory } = load('./MonitorData');
  const a = { ...point, timestamp: '2025-03-04T12:00:02Z' };
  const b = { ...point, cpu: 50, memory: 60, disk: 80, timestamp: '2025-03-04T12:00:09Z' };
  const c = { ...point, timestamp: '2025-03-04T12:03:04Z' };
  const rows = aggregateHistory([metrics, other], [[a, c], [b]]);
  assert.equal(rows.length, 3);
  assert.equal(rows[0].cpu, 40);
  assert.equal(rows[0].memory, 50);
  assert.equal(rows[0].disk, 70);
  assert.equal(rows[0].net_rx_speed, 200);
  assert(Number.isNaN(rows[1].cpu));
  assert.equal(rows[2].cpu, 10);
  response = url => url.includes('/history') ? ok([a, b, c]) : normal(url);
  cards.add('4', true, false);
  await cards.refresh('4', 'all');
  assert.equal(views.get('4').data.disk, '80%');
  assert.equal(requests.length, 4);
});

test('peak chooses one host across CPU/RAM/disk, keeps its four readings together and fetches only its history', async () => {
  cards.add('5', true, true);
  await wait();
  const winner = views.get('5');
  assert.equal(winner.metric, 'disk');
  assert.equal(winner.title, 'Server b');
  assert.equal(winner.data.cpu, '60%');
  assert.equal(winner.data.memory, '10%');
  assert.equal(winner.data.disk, '90%');
  assert.equal(requests.length, 3);
  assert.match(requests[2][0], /hosts\/b\/api\/v1\/metrics\/history/);
  response = url => url.includes('/hosts/b/') ? { statusCode: 503 } : normal(url);
  await cards.refresh('5');
  assert.equal(views.get('5').title, 'Server a');
  assert.equal(views.get('5').metric, 'memory');
  assert.equal(views.get('5').cardIndex, '1/2');
  response = url => url.includes('/hosts/a/') ? ok({ ...metrics, cpu_usage: 98 }) : normal(url);
  await cards.refresh('5');
  assert.equal(views.get('5').metric, 'cpu');
  assert.equal(views.get('5').data.cpu, '98%');
});
