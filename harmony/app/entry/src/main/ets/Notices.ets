import { readLanguage } from './Language';
import { common } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { enabled, Option } from './ConnectionSettings';

export async function authorize(ctx: common.UIAbilityContext): Promise<boolean> {
  try {
    if (await notificationManager.isNotificationEnabled()) return true;
    await notificationManager.requestEnableNotification(ctx);
    return await notificationManager.isNotificationEnabled();
  } catch {
    return false;
  }
}

const DROP_ID: number = 1701;
const SCENE_ID: number = 1702;

// NotificationKit completes asynchronously. Serialize changes to the shared
// outage slot across page recreation without blocking VPN operations.
let dropUpdates: Promise<void> = Promise.resolve();

function updateDrop(action: () => Promise<void>): void {
  dropUpdates = dropUpdates.then(action).catch((): void => {});
}

enum DropNotice { None, Reconnecting, Disconnected }

// One observer in the UI process. Only reconciled replies and confirmed
// process exits reach it. No profile data is passed to NotificationKit.
export class SessionNotices {
  private active: boolean = false;
  private drop: DropNotice = DropNotice.None;
  private outages: number = 0;
  private selected: number = 0;
  private redialTarget: number = 0;

  reset(target: number = 0): void {
    this.active = false;
    this.drop = DropNotice.None;
    this.selected = 0;
    this.redialTarget = target;
  }

  stopped(): void {
    this.reset();
    // A previous UI instance may have posted it, even if alerts are now off.
    updateDrop(() => notificationManager.cancel(DROP_ID));
  }

  lost(dir: string, retryNow: boolean, mayRecover: boolean = retryNow): void {
    if (this.active) {
      this.active = false;
      if (enabled(dir, Option.NotifyDrop)) {
        this.drop = retryNow ? DropNotice.Reconnecting : DropNotice.Disconnected;
        this.post(dir, Option.NotifyDrop, retryNow ? '意外断线，正在重连' : '连接已中断',
          retryNow ? 'Connection lost. Reconnecting…' : 'Connection lost');
      }
    } else if (!retryNow) {
      this.finishDrop(dir, false);
    }
    // Foreground recovery can still replace a disconnected notice after a background exit.
    if (!mayRecover) this.reset();
  }

  private finishDrop(dir: string, recovered: boolean): void {
    if (this.drop === DropNotice.None) return;
    if (!enabled(dir, Option.NotifyDrop)) {
      updateDrop(() => notificationManager.cancel(DROP_ID));
      this.drop = DropNotice.None;
    } else if (recovered) {
      this.post(dir, Option.NotifyDrop, '已重连', 'Reconnected');
      this.drop = DropNotice.None;
    } else if (this.drop === DropNotice.Reconnecting) {
      this.post(dir, Option.NotifyDrop, '连接已中断', 'Connection lost');
      this.drop = DropNotice.Disconnected;
    }
  }

  connected(dir: string, selected: number, outages: number = 0): void {
    // The first accepted snapshot establishes a baseline after UI recreation.
    if (this.active && outages > this.outages) this.lost(dir, true);
    this.outages = outages;
    this.finishDrop(dir, true);
    this.active = true;
    if (!selected) return;
    if ((this.selected > 0 && this.selected !== selected) || this.redialTarget === selected) {
      if (enabled(dir, Option.NotifyScene)) {
        this.post(dir, Option.NotifyScene, '场景已切换', 'Scenario switched');
      }
    }
    this.redialTarget = 0;
    this.selected = selected;
  }

  private post(dir: string, option: Option, zh: string, en: string): void {
    const text = readLanguage(dir) === 'en' ? en : zh;
    if (option === Option.NotifyDrop) {
      updateDrop(() => this.publish(DROP_ID, text));
    } else {
      this.publish(SCENE_ID, text).catch((): void => {});
    }
  }

  private async publish(id: number, text: string): Promise<void> {
    await notificationManager.publish({
      id: id,
      notificationSlotType: notificationManager.SlotType.SERVICE_INFORMATION,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: 'XDial', text: text }
      }
    });
  }
}
