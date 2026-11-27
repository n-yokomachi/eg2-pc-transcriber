import { OsEventTypeList, waitForEvenAppBridge } from '@evenrealities/even_hub_sdk'
import { Connection } from './connection'
import { GlassesRenderer, eventTypeOf, screenFor } from './glasses/render'
import { mountPhoneUi, type Status } from './phone/ui'
import { setPausedMsg, setSettingsMsg, type CaptionMsg, type StateMsg } from './protocol'

const WS_URL = 'wss://my-mac.tailXXXX.ts.net'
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

// createStartUpPageContainer が終わるまでグラスには送らない
let glassesReady = false
const redraw = () => {
  if (glassesReady) renderer.show(screenFor(state, caption, status))
}

const token = ((await bridge.getLocalStorage(TOKEN_KEY).catch(() => '')) ?? '').trim()

const phone = mountPhoneUi(token, {
  onToken: (t) => {
    void bridge.setLocalStorage(TOKEN_KEY, t).catch(() => false)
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

function setStatus(s: Status): void {
  status = s
  phone.setStatus(s)
  redraw()
}

// 古い接続の通知は conn !== c で捨てる
function connect(t: string): void {
  const old = conn
  conn = null
  old?.stop()
  state = null
  caption = EMPTY_CAPTION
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
      conn?.send(setPausedMsg(!(state?.paused ?? false)))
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

connect(token)
redraw()
