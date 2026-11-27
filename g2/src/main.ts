import { OsEventTypeList, waitForEvenAppBridge } from '@evenrealities/even_hub_sdk'
import { Connection } from './connection'
import { GlassesRenderer, STOPPED_GRACE_MS, eventTypeOf, screenFor } from './glasses/render'
import { INITIAL_LINK, linkOnState, linkOnStatus, type Link } from './phone/link'
import { mountPhoneUi, type Status } from './phone/ui'
import { setPausedMsg, setSettingsMsg, type CaptionMsg, type StateMsg } from './protocol'

// 接続先は g2/.env.local の VITE_MAC_HOST。vite.config.ts が未設定のビルドを止める
const WS_URL = `wss://${import.meta.env.VITE_MAC_HOST}`
const TOKEN_KEY = 'g2captions.token.v1'
const EMPTY_CAPTION: CaptionMsg = { type: 'caption', final: [], partial: '' }
// 起動直後に誤って届く終了イベントを無視する時間（ほかの G2 アプリでの実測）
const EXIT_GRACE_MS = 3000

window.addEventListener('error', (e) => e.preventDefault())
window.addEventListener('unhandledrejection', (e) => e.preventDefault())

const bridge = await waitForEvenAppBridge()
const renderer = new GlassesRenderer(bridge)

let state: StateMsg | null = null
let caption: CaptionMsg = EMPTY_CAPTION
let status: Status = 'closed'
let conn: Connection | null = null
let link: Link = INITIAL_LINK
// running が false になった時刻。一時停止中と動いているときは null
let stoppedSince: number | null = null
// 起動時のトークンで接続する前に、利用者が保存したトークンで接続したか
let userConnected = false

// createStartUpPageContainer が終わるまでグラスには送らない
let glassesReady = false
const redraw = () => {
  if (!glassesReady) return
  const stoppedFor = stoppedSince === null ? 0 : performance.now() - stoppedSince
  renderer.show(screenFor(state, caption, status, stoppedFor))
}

const savedToken = ((await bridge.getLocalStorage(TOKEN_KEY).catch(() => '')) ?? '').trim()
// シミュレーターではトークンを入力しづらいので、開発用サーバーで動かすときだけ .env.development.local の値を使う。
// ビルドした配布用の版では import.meta.env.DEV が false になり、この値は使われない。
const token = savedToken || (import.meta.env.DEV ? (import.meta.env.VITE_DEV_TOKEN ?? '').trim() : '')

const phone = mountPhoneUi(token, {
  onToken: (t) => {
    void bridge.setLocalStorage(TOKEN_KEY, t).catch(() => false)
    userConnected = true
    connect(t)
  },
  onSettings: (language, display) => conn?.send(setSettingsMsg(language, display)),
})

// スマホの画面を先に出し、グラスの初期化が失敗してもトークンを入力できるようにする
await renderer.init().then(
  () => {
    glassesReady = true
  },
  () => {},
)

function setLink(l: Link): void {
  link = l
  phone.setStatus(l.phone)
}

// state はソケットごとに届くので、開いていないときは捨てる
function setStatus(s: Status): void {
  status = s
  if (s !== 'open') {
    state = null
    stoppedSince = null
  }
  setLink(linkOnStatus(link, s))
  redraw()
}

function trackRunning(s: StateMsg): void {
  if (s.running || s.paused) {
    stoppedSince = null
  } else if (stoppedSince === null) {
    stoppedSince = performance.now()
    // 待つ時間が過ぎたら描き直す。setTimeout の誤差で早く呼ばれても足りるように少し遅らせる
    setTimeout(redraw, STOPPED_GRACE_MS + 50)
  }
}

// 古い接続の通知は conn !== c で捨てる
function connect(t: string): void {
  const old = conn
  conn = null
  old?.stop()
  state = null
  stoppedSince = null
  caption = EMPTY_CAPTION
  link = INITIAL_LINK
  if (!t) {
    setStatus('closed')
    return
  }
  const c: Connection = new Connection({
    url: WS_URL,
    token: t,
    onState: (s) => {
      if (conn !== c) return
      state = s
      trackRunning(s)
      setLink(linkOnState())
      phone.setState(s)
      redraw()
    },
    onCaption: (m) => {
      if (conn !== c) return
      caption = m
      redraw()
    },
    onStatus: (s) => {
      if (conn === c) setStatus(s)
    },
  })
  conn = c
  c.start()
}

const listenerStart = performance.now()
bridge.onEvenHubEvent((ev) => {
  switch (eventTypeOf(ev)) {
    case OsEventTypeList.CLICK_EVENT:
      // state が届く前は接続が確立していない
      if (!state) break
      conn?.send(setPausedMsg(!state.paused))
      break
    case OsEventTypeList.DOUBLE_CLICK_EVENT:
      conn?.stop()
      void bridge.shutDownPageContainer(0)
      break
    case OsEventTypeList.SYSTEM_EXIT_EVENT:
    case OsEventTypeList.ABNORMAL_EXIT_EVENT:
      if (performance.now() - listenerStart < EXIT_GRACE_MS) return
      conn?.stop()
      break
  }
})

// グラスの初期化を待つ間に利用者がトークンを保存していたら、その接続を残す
if (!userConnected) connect(token)
redraw()
