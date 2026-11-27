import {
  CreateStartUpPageContainer,
  OsEventTypeList,
  TextContainerProperty,
  TextContainerUpgrade,
  type EvenAppBridge,
  type EvenHubEvent,
} from '@evenrealities/even_hub_sdk'
import type { CaptionMsg, StateMsg } from '../protocol'
import { BORDER, FINAL_BOX, PADDING, PARTIAL_BOX, fitTail, type Box } from './layout'

export type Screen = { final: string; partial: string }
export type GlassesBridge = Pick<EvenAppBridge, 'createStartUpPageContainer' | 'textContainerUpgrade'>

const DISCONNECTED = 'Macに接続していません'
const PAUSED = '一時停止中（タップで再開）'
const STOPPED = 'Macで停止中'
/** 接続の直後は running が false でも少し待ってから停止中と出す（ミリ秒） */
export const STOPPED_GRACE_MS = 3000

/**
 * state が届くまではトークンが通ったか分からないので、未接続として出す。
 * stoppedForMs は running が false になってからの時間（ミリ秒）。
 */
export function screenFor(
  state: StateMsg | null,
  caption: CaptionMsg,
  status: 'connecting' | 'open' | 'closed',
  stoppedForMs = 0,
): Screen {
  if (status !== 'open' || !state) return { final: DISCONNECTED, partial: '' }
  if (state.paused) return { final: PAUSED, partial: '' }
  if (!state.running && stoppedForMs >= STOPPED_GRACE_MS) return { final: STOPPED, partial: '' }
  return {
    final: fitTail(caption.final.join('\n'), FINAL_BOX.innerWidth, FINAL_BOX.maxLines),
    partial: fitTail(caption.partial, PARTIAL_BOX.innerWidth, PARTIAL_BOX.maxLines),
  }
}

/** タップは textEvent か sysEvent で届く。eventType の省略は PB の既定値の CLICK_EVENT */
export function eventTypeOf(ev: EvenHubEvent): OsEventTypeList | undefined {
  if (ev.textEvent) return ev.textEvent.eventType ?? OsEventTypeList.CLICK_EVENT
  if (ev.sysEvent) return ev.sysEvent.eventType ?? OsEventTypeList.CLICK_EVENT
  return undefined
}

type Slot = { id: number; name: keyof Screen }
const SLOTS: Slot[] = [
  { id: 1, name: 'final' },
  { id: 2, name: 'partial' },
]

// layout.ts が行数を求めたときと同じ枠と余白で箱を作る
const container = (box: Box, id: number, name: string, textColor: number, isEventCapture: number) =>
  new TextContainerProperty({
    xPosition: box.x,
    yPosition: box.y,
    width: box.width,
    height: box.height,
    borderWidth: BORDER,
    borderColor: 0,
    paddingLength: PADDING,
    containerID: id,
    containerName: name,
    textColor,
    isEventCapture,
    content: ' ',
  })

export class GlassesRenderer {
  private sent: Partial<Screen> = {}
  private next: Screen | null = null
  private sending = false

  constructor(private readonly bridge: GlassesBridge) {}

  async init(): Promise<void> {
    await this.bridge.createStartUpPageContainer(
      new CreateStartUpPageContainer({
        containerTotalNum: 2,
        textObject: [
          container(FINAL_BOX, 1, 'final', 4, 1),
          container(PARTIAL_BOX, 2, 'partial', 2, 0),
        ],
      }),
    )
  }

  /** 待たずに返す。送信中は最新の画面だけを持ち、送信後に1回だけ送る */
  show(s: Screen): void {
    this.next = s
    if (!this.sending) void this.drain()
  }

  private async drain(): Promise<void> {
    this.sending = true
    while (this.next) {
      const s = this.next
      this.next = null
      const changed = SLOTS.filter((slot) => this.sent[slot.name] !== s[slot.name])
      // ブリッジへは1つずつ送る
      for (const slot of changed) await this.upgrade(slot, s[slot.name])
    }
    this.sending = false
  }

  private async upgrade(slot: Slot, content: string): Promise<void> {
    try {
      const ok = await this.bridge.textContainerUpgrade(
        new TextContainerUpgrade({ containerID: slot.id, containerName: slot.name, content: content || ' ' }),
      )
      // 失敗した内容は送っていない扱いにして、次の show で送り直す
      if (ok) this.sent[slot.name] = content
    } catch {
      // ブリッジの失敗は次の show で送り直す
    }
  }
}
