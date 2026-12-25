import { Want } from '@kit.AbilityKit';
import { FormExtensionAbility, formBindingData, formInfo } from '@kit.FormKit';
import { MonitorStore } from './MonitorStore';
import { CardUpdates, Display } from './CardUpdates';

interface CardEvent {
  action?: string;
  choice?: string;
}

export default class MonitorForm extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const id = String(want.parameters?.[formInfo.FormParam.IDENTITY_KEY] ?? '');
    const dimension = Number(want.parameters?.[formInfo.FormParam.DIMENSION_KEY]);
    const wide = dimension === formInfo.FormDimension.Dimension_2_4;
    const peak = want.parameters?.[formInfo.FormParam.NAME_KEY] === 'MonitorPeak';
    try {
      return new CardUpdates(new MonitorStore(this.context.filesDir)).add(id, wide, peak);
    } catch (_) {
      const fallback = new Display();
      fallback.wide = wide;
      return formBindingData.createFormBindingData(fallback);
    }
  }

  onUpdateForm(id: string): void {
    this.update(id, 'refresh');
  }

  onFormEvent(id: string, message: string): void {
    try {
      const event = JSON.parse(message) as CardEvent;
      if (event.action === 'select' || event.action === 'all' ||
        event.action === 'refresh' || event.action === 'configure') {
        this.update(id, event.action, Number(event.choice ?? -1));
      }
    } catch (_) {
      // Ignore malformed launcher events.
    }
  }

  private update(id: string, action: string, choice: number = -1): void {
    new CardUpdates(new MonitorStore(this.context.filesDir)).refresh(id, action, choice).catch(() => {});
  }

  onRemoveForm(id: string): void {
    new MonitorStore(this.context.filesDir).remove(id);
  }
}
