import { helloMsg, parseServerMessage, type CaptionMsg, type StateMsg } from './protocol'

const BACKOFF_MS = [1000, 2000, 4000, 8000, 15000]

export interface ConnectionOptions {
  url: string
  token: string
  onState(s: StateMsg): void
  onCaption(c: CaptionMsg): void
  onStatus(s: 'connecting' | 'open' | 'closed'): void
  WebSocketImpl?: typeof WebSocket
  setTimer?: (fn: () => void, ms: number) => unknown
  clearTimer?: (id: unknown) => void
}

export class Connection {
  private ws: WebSocket | null = null
  private timer: unknown = null
  private attempt = 0
  private stopped = true
  private readonly WS: typeof WebSocket
  private readonly setTimer: (fn: () => void, ms: number) => unknown
  private readonly clearTimer: (id: unknown) => void

  constructor(private readonly opts: ConnectionOptions) {
    this.WS = opts.WebSocketImpl ?? WebSocket
    this.setTimer = opts.setTimer ?? ((fn, ms) => setTimeout(fn, ms))
    this.clearTimer = opts.clearTimer ?? ((id) => clearTimeout(id as ReturnType<typeof setTimeout>))
  }

  start(): void {
    if (!this.stopped) return
    this.stopped = false
    this.attempt = 0
    this.connect()
  }

  stop(): void {
    this.stopped = true
    if (this.timer !== null) {
      this.clearTimer(this.timer)
      this.timer = null
    }
    const ws = this.ws
    this.ws = null
    if (ws) {
      ws.onopen = ws.onmessage = ws.onclose = ws.onerror = null
      ws.close()
    }
    this.opts.onStatus('closed')
  }

  send(raw: string): void {
    if (this.ws && this.ws.readyState === this.WS.OPEN) this.ws.send(raw)
  }

  private scheduleReconnect(): void {
    const ms = BACKOFF_MS[Math.min(this.attempt, BACKOFF_MS.length - 1)]
    this.attempt++
    this.timer = this.setTimer(() => this.connect(), ms)
  }

  private connect(): void {
    if (this.stopped) return
    this.timer = null
    this.opts.onStatus('connecting')
    let ws: WebSocket
    try {
      ws = new this.WS(this.opts.url)
    } catch {
      this.opts.onStatus('closed')
      this.scheduleReconnect()
      return
    }
    this.ws = ws
    ws.onopen = () => {
      if (this.ws !== ws) return
      this.opts.onStatus('open')
      ws.send(helloMsg(this.opts.token))
    }
    ws.onmessage = (e) => {
      if (this.ws !== ws || typeof e.data !== 'string') return
      const msg = parseServerMessage(e.data)
      if (!msg) return
      this.attempt = 0
      if (msg.type === 'state') this.opts.onState(msg)
      else this.opts.onCaption(msg)
    }
    ws.onclose = () => {
      if (this.ws !== ws) return
      this.ws = null
      this.opts.onStatus('closed')
      if (this.stopped) return
      this.scheduleReconnect()
    }
    ws.onerror = () => {}
  }
}
