import { describe, expect, it } from 'vitest'
import { Connection } from './connection'
import type { CaptionMsg, StateMsg } from './protocol'

class FakeWS {
  static instances: FakeWS[] = []
  static OPEN = 1
  readyState = 0
  sent: string[] = []
  onopen: (() => void) | null = null
  onmessage: ((e: { data: unknown }) => void) | null = null
  onclose: (() => void) | null = null
  onerror: (() => void) | null = null
  static throwNext = false
  constructor(public url: string) {
    if (FakeWS.throwNext) {
      FakeWS.throwNext = false
      throw new Error('boom')
    }
    FakeWS.instances.push(this)
  }
  send(s: string) {
    this.sent.push(s)
  }
  close() {
    this.readyState = 3
    this.onclose?.()
  }
  open() {
    this.readyState = 1
    this.onopen?.()
  }
  recv(s: string) {
    this.onmessage?.({ data: s })
  }
}

const state: StateMsg = { type: 'state', language: 'ja', display: 'translated', running: true, paused: false }
const caption: CaptionMsg = { type: 'caption', final: ['a'], partial: 'b' }

function setup() {
  FakeWS.instances = []
  const timers: { fn: () => void; ms: number; id: number; cleared: boolean }[] = []
  const states: StateMsg[] = []
  const captions: CaptionMsg[] = []
  const statuses: string[] = []
  const conn = new Connection({
    url: 'wss://x',
    token: 'tok',
    onState: (s) => states.push(s),
    onCaption: (c) => captions.push(c),
    onStatus: (s) => statuses.push(s),
    WebSocketImpl: FakeWS as unknown as typeof WebSocket,
    setTimer: (fn, ms) => {
      const t = { fn, ms, id: timers.length, cleared: false }
      timers.push(t)
      return t.id
    },
    clearTimer: (id) => {
      timers[id as number].cleared = true
    },
  })
  const fire = () => {
    const t = timers.filter((x) => !x.cleared).pop()!
    t.cleared = true
    t.fn()
  }
  return { conn, timers, states, captions, statuses, fire }
}
const last = () => FakeWS.instances[FakeWS.instances.length - 1]

describe('Connection', () => {
  it('sends hello first on open', () => {
    const { conn, statuses } = setup()
    conn.start()
    expect(statuses).toEqual(['connecting'])
    last().open()
    expect(last().sent).toEqual([JSON.stringify({ type: 'hello', token: 'tok' })])
    expect(statuses).toEqual(['connecting', 'open'])
  })

  it('routes state and caption, ignores garbage', () => {
    const { conn, states, captions } = setup()
    conn.start()
    last().open()
    last().recv(JSON.stringify(state))
    last().recv(JSON.stringify(caption))
    last().recv('garbage')
    expect(states).toEqual([state])
    expect(captions).toEqual([caption])
  })

  it('backs off 1,2,4,8,15,15 and resets after a message', () => {
    const { conn, timers, fire } = setup()
    conn.start()
    for (let i = 0; i < 6; i++) {
      last().close()
      fire()
    }
    expect(timers.map((t) => t.ms)).toEqual([1000, 2000, 4000, 8000, 15000, 15000])
    last().open()
    last().recv('garbage')
    last().close()
    expect(timers[timers.length - 1].ms).toBe(15000)
    fire()
    last().open()
    last().recv(JSON.stringify(state))
    last().close()
    expect(timers[timers.length - 1].ms).toBe(1000)
  })

  it('stop() prevents reconnects', () => {
    const { conn, timers, statuses } = setup()
    conn.start()
    last().close()
    expect(timers.length).toBe(1)
    conn.stop()
    expect(timers[0].cleared).toBe(true)
    expect(statuses[statuses.length - 1]).toBe('closed')
    const n = FakeWS.instances.length
    timers[0].fn()
    expect(FakeWS.instances.length).toBe(n)
    expect(timers.length).toBe(1)
  })

  it('ignores events from a stale socket after stop()', () => {
    const { conn, timers, states, statuses } = setup()
    conn.start()
    const ws = last()
    ws.open()
    const { onmessage, onclose } = ws
    conn.stop()
    const count = statuses.length
    onmessage?.({ data: JSON.stringify(state) })
    onclose?.()
    expect(states).toEqual([])
    expect(statuses.length).toBe(count)
    expect(timers.length).toBe(0)
  })

  it('schedules a reconnect when the WebSocket constructor throws', () => {
    const { conn, timers, statuses, fire } = setup()
    FakeWS.throwNext = true
    conn.start()
    expect(statuses).toEqual(['connecting', 'closed'])
    expect(timers.map((t) => t.ms)).toEqual([1000])
    fire()
    expect(FakeWS.instances.length).toBe(1)
    expect(statuses[statuses.length - 1]).toBe('connecting')
  })

  it('stop() while open closes without reconnecting; send drops when not open', () => {
    const { conn, timers } = setup()
    conn.start()
    conn.send('early')
    last().open()
    conn.send('x')
    expect(last().sent).toHaveLength(2)
    conn.stop()
    expect(timers.length).toBe(0)
    conn.send('y')
    expect(last().sent).toHaveLength(2)
  })
})
