import { util } from '@kit.ArkTS';
import { formBindingData, formProvider } from '@kit.FormKit';
import { loadMonitor, Refresh } from './MonitorClient';
import { Snapshot } from './MonitorData';
import { Card, Host, MonitorStore } from './MonitorStore';

export class Display {
  title: string = 'ServerBox';
  cardIndex: string = '';
  mode: string = '';
  choices: string[] = [];
  metric: string = '';
  wide: boolean = false;
  status: string = 'empty';
  data: Snapshot = new Snapshot();
}

function render(card: Card, hosts: Host[], status: string): formBindingData.FormBindingData {
  const view = new Display();
  view.wide = card.wide;
  view.mode = card.mode;
  if (hosts.length > 0) {
    if (card.choices) {
      view.status = 'choose';
      view.choices = hosts.map((h: Host) => h.name);
    } else {
      const id = card.mode === 'peak' ? card.leader : card.hostId;
      const selected = hosts.filter((h: Host) => h.id === id)[0];
      view.title = selected?.name ?? '';
      if (card.mode !== 'host' && card.online !== undefined) view.cardIndex = card.online + '/' + hosts.length;
      view.data = card.reading ?? new Snapshot();
      view.status = status;
      view.metric = card.metric ?? '';
    }
  }
  return formBindingData.createFormBindingData(view);
}

function clearReading(card: Card): void {
  card.reading = undefined;
  card.leader = undefined;
  card.metric = undefined;
  card.online = undefined;
}

// A fixed card is bound to a stable server id, never a position in the
// synchronized list. Only display names and metrics cross into the launcher.
export class CardUpdates {
  private store: MonitorStore;

  constructor(store: MonitorStore) {
    this.store = store;
  }

  add(id: string, wide: boolean, peak: boolean): formBindingData.FormBindingData {
    const hosts = this.store.hosts();
    let card = this.store.read(id);
    if (!card || (card.mode === 'peak') !== peak) {
      card = { mode: peak ? 'peak' : 'choose', hostId: '', wide: wide, revision: '' };
    }
    card.wide = wide;
    this.prepare(id, card, hosts);
    this.fetch(id, card, hosts).catch(() => {});
    return render(card, hosts, 'loading');
  }

  private prepare(id: string, card: Card, hosts: Host[]): void {
    if (card.mode === 'host') {
      const target = hosts.filter((h: Host) => h.id === card.hostId)[0];
      if (!target) card.mode = 'choose';
      if (target?.nodeId !== card.route) clearReading(card);
      card.route = target?.nodeId;
    }
    if (card.mode === 'choose') {
      card.choices = hosts.map((h: Host) => h.id);
      clearReading(card);
    }
    if (!hosts.length || (card.leader && !hosts.some((h: Host) => h.id === card.leader))) {
      clearReading(card);
    }
    card.revision = util.generateRandomUUID();
    this.store.write(id, card);
  }

  async refresh(id: string, action: string = 'refresh', choice: number = -1): Promise<void> {
    const card = this.store.read(id);
    if (!card) return;
    const hosts = this.store.hosts();
    if (card.mode !== 'peak') {
      if (action === 'configure') {
        card.mode = 'choose';
      } else if (card.choices && action === 'all') {
        card.mode = 'all';
        card.choices = undefined;
        card.hostId = '';
      } else if (card.choices && action === 'select' && card.choices[choice]) {
        card.mode = 'host';
        card.hostId = card.choices[choice];
        card.choices = undefined;
      }
    }
    this.prepare(id, card, hosts);
    await formProvider.updateForm(id, render(card, hosts, 'loading'));
    await this.fetch(id, card, hosts);
  }

  private async fetch(id: string, card: Card, hosts: Host[]): Promise<void> {
    if (card.choices || hosts.length === 0) return;
    const targets = card.mode === 'host' ? hosts.filter((h: Host) => h.id === card.hostId) : hosts;
    let result = new Refresh();
    try {
      result = await loadMonitor(targets, card.mode, card.wide);
    } catch (_) {
      // Keep the last successful sample and mark it offline. Platform
      // errors may contain request details and must not be logged.
    }
    if (this.store.read(id)?.revision !== card.revision) return;
    if (JSON.stringify(this.store.hosts()) !== JSON.stringify(hosts)) return;
    card.online = result.online;
    if (result.reading) {
      card.reading = result.reading;
      card.leader = result.leader;
      card.metric = result.metric;
    }
    this.store.write(id, card);
    await formProvider.updateForm(id, render(card, hosts, result.status));
  }

  refreshPlaced(): void {
    for (const id of this.store.cardIds()) {
      this.refresh(id).catch(() => {});
    }
  }
}
