import { OsEventTypeList, type EvenHubEvent } from '@evenrealities/even_hub_sdk'
import { describe, expect, test } from 'vitest'
import type { CaptionMsg, StateMsg } from '../protocol'
import { GlassesRenderer, STOPPED_GRACE_MS, eventTypeOf, screenFor, type GlassesBridge, type Screen } from './render'

const state: StateMsg = { type: 'state', language: 'en', display: 'translated', running: true, paused: false }
const emptyCaption: CaptionMsg = { type: 'caption', final: [], partial: '' }
const cap: CaptionMsg = { type: 'caption', final: ['a', 'b'], partial: 'c' }

type Upgrade = { containerID?: number; containerName?: string; content?: string }

function fakeBridge(resolveUpgrade = true) {
  const upgrades: Upgrade[] = []
  const pending: Array<() => void> = []
  const creates: unknown[] = []
  const bridge = {
    createStartUpPageContainer: async (c: unknown) => {
      creates.push(c)
      return 0
    },
    textContainerUpgrade: (u: Upgrade) => {
      upgrades.push(u)
      if (resolveUpgrade) return Promise.resolve(true)
      return new Promise<boolean>((r) => pending.push(() => r(true)))
    },
  } as unknown as GlassesBridge
  const flush = async () => {
    for (let i = 0; i < 10; i++) await Promise.resolve()
  }
  const release = async () => {
    while (pending.length) {
      pending.shift()!()
      await flush()
    }
  }
  return { bridge, upgrades, creates, flush, release }
}

describe('screenFor', () => {
  test('disconnected shows message', () => {
    expect(screenFor(null, emptyCaption, 'closed').final).toBe('Macに接続していません')
    expect(screenFor(state, cap, 'connecting').final).toBe('Macに接続していません')
  })
  test('open without state is not connected yet', () => {
    expect(screenFor(null, cap, 'open')).toEqual({ final: 'Macに接続していません', partial: '' })
  })
  test('stopped on Mac shows message only after the grace period', () => {
    const stopped = { ...state, running: false }
    expect(screenFor(stopped, cap, 'open', STOPPED_GRACE_MS - 1)).toEqual({ final: 'a\nb', partial: 'c' })
    expect(screenFor(stopped, cap, 'open', STOPPED_GRACE_MS)).toEqual({ final: 'Macで停止中', partial: '' })
    expect(screenFor(stopped, cap, 'open')).toEqual({ final: 'a\nb', partial: 'c' })
  })
  test('paused wins over stopped', () => {
    const paused = { ...state, running: false, paused: true }
    expect(screenFor(paused, cap, 'open', STOPPED_GRACE_MS).final).toBe('一時停止中（タップで再開）')
  })
  test('running ignores the stopped time', () => {
    expect(screenFor(state, cap, 'open', STOPPED_GRACE_MS)).toEqual({ final: 'a\nb', partial: 'c' })
  })
  test('paused shows hint', () => {
    expect(screenFor({ ...state, paused: true }, cap, 'open').final).toBe('一時停止中（タップで再開）')
  })
  test('connected with empty caption is blank', () => {
    expect(screenFor(state, emptyCaption, 'open')).toEqual({ final: '', partial: '' })
  })
  test('joins finals and fits', () => {
    expect(screenFor(state, cap, 'open')).toEqual({ final: 'a\nb', partial: 'c' })
  })
})

describe('GlassesRenderer', () => {
  test('init creates two text containers', async () => {
    const f = fakeBridge()
    await new GlassesRenderer(f.bridge).init()
    const c = f.creates[0] as { containerTotalNum: number; textObject: Record<string, unknown>[] }
    expect(c.containerTotalNum).toBe(2)
    expect(c.textObject[0]).toMatchObject({ containerID: 1, containerName: 'final', textColor: 4, isEventCapture: 1 })
    expect(c.textObject[1]).toMatchObject({ containerID: 2, containerName: 'partial', textColor: 2, isEventCapture: 0 })
  })

  test('show() updates only changed containers', async () => {
    const f = fakeBridge()
    const r = new GlassesRenderer(f.bridge)
    await r.init()
    const s: Screen = { final: 'x', partial: 'y' }
    r.show(s)
    await f.flush()
    r.show({ ...s })
    await f.flush()
    expect(f.upgrades.map((u) => [u.containerID, u.containerName])).toEqual([
      [1, 'final'],
      [2, 'partial'],
    ])
    r.show({ final: 'x', partial: 'z' })
    await f.flush()
    expect(f.upgrades).toHaveLength(3)
    expect(f.upgrades[2]).toMatchObject({ containerID: 2, containerName: 'partial', content: 'z' })
  })

  test('show() keeps only the latest while sending', async () => {
    const f = fakeBridge(false)
    const r = new GlassesRenderer(f.bridge)
    await r.init()
    r.show({ final: 'A', partial: 'A' })
    await f.flush()
    r.show({ final: 'B', partial: 'B' })
    r.show({ final: 'C', partial: 'C' })
    await f.release()
    expect(f.upgrades.map((u) => u.content)).toEqual(['A', 'A', 'C', 'C'])
  })
})

describe('GlassesRenderer sends one container at a time', () => {
  test('the second upgrade waits for the first', async () => {
    const f = fakeBridge(false)
    const r = new GlassesRenderer(f.bridge)
    await r.init()
    r.show({ final: 'A', partial: 'B' })
    await f.flush()
    expect(f.upgrades.map((u) => u.content)).toEqual(['A'])
    await f.release()
    expect(f.upgrades.map((u) => u.content)).toEqual(['A', 'B'])
  })
})

describe('eventTypeOf', () => {
  test('textEvent without eventType is a tap', () => {
    expect(eventTypeOf({ textEvent: { containerID: 1 } } as EvenHubEvent)).toBe(OsEventTypeList.CLICK_EVENT)
  })
  test('tap arrives as textEvent or sysEvent', () => {
    expect(eventTypeOf({ textEvent: { eventType: 0 } } as EvenHubEvent)).toBe(OsEventTypeList.CLICK_EVENT)
    expect(eventTypeOf({ sysEvent: {} } as EvenHubEvent)).toBe(OsEventTypeList.CLICK_EVENT)
  })
  test('double tap and exit come from sysEvent', () => {
    expect(eventTypeOf({ sysEvent: { eventType: 3 } } as EvenHubEvent)).toBe(OsEventTypeList.DOUBLE_CLICK_EVENT)
    expect(eventTypeOf({ sysEvent: { eventType: 7 } } as EvenHubEvent)).toBe(OsEventTypeList.SYSTEM_EXIT_EVENT)
  })
  test('other events have no type', () => {
    expect(eventTypeOf({} as EvenHubEvent)).toBeUndefined()
  })
})
