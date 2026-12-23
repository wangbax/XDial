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

// One observer in the UI process. Only reconciled replies and confirmed
// process exits reach it. No profile data is passed to NotificationKit.
export class SessionNotices {
  private active: boolean = false;
  private interrupted: boolean = false;
  private selected: number = 0;
  private redialTarget: number = 0;

  reset(target: number = 0): void {
    this.active = false;
    this.interrupted = false;
    this.selected = 0;
    this.redialTarget = target;
  }

  stopped(): void {
    this.reset();
    // A previous UI instance may have posted it, even if alerts are now off.
    updateDrop(() => notificationManager.cancel(DROP_ID));
  }

  lost(dir: string, recovering: boolean): void {
    if (this.active) {
      this.active = false;
      this.interrupted = enabled(dir, Option.NotifyDrop);
      if (this.interrupted) {
        this.post(dir, Option.NotifyDrop, recovering ? '意外断线，正在重连' : '连接已中断',
          recovering ? 'Connection lost. Reconnecting…' : 'Connection lost');
      }
    }
    if (!recovering) this.reset();
  }

  connected(dir: string, selected: number): void {
    if (this.interrupted && enabled(dir, Option.NotifyDrop)) {
      this.post(dir, Option.NotifyDrop, '已重连', 'Reconnected');
    }
    this.interrupted = false;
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
