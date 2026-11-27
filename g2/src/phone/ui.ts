import type { Display, Language, StateMsg } from '../protocol'
import type { PhoneStatus } from './link'

export type Status = 'connecting' | 'open' | 'closed'

export interface PhoneHandlers {
  onToken(token: string): void
  onSettings(language: Language, display: Display): void
}

export interface PhoneUi {
  setStatus(s: PhoneStatus): void
  setState(s: StateMsg): void
}

const STATUS_TEXT: Record<PhoneStatus, string> = {
  connecting: '接続中',
  connected: '接続しました',
  closed: '切断されました',
  rejected: '接続できません。トークンを確認してください',
}

export function mountPhoneUi(token: string, h: PhoneHandlers): PhoneUi {
  const app = document.querySelector<HTMLDivElement>('#app')!
  app.innerHTML = `
    <div class="gc-root">
      <label class="gc-lbl" for="gc-token">トークン</label>
      <div class="gc-row">
        <input id="gc-token" type="password" autocomplete="off" autocapitalize="off" spellcheck="false" />
        <button id="gc-save" type="button">保存</button>
      </div>
      <p class="gc-status" id="gc-status"></p>

      <label class="gc-lbl" for="gc-language">音声の言語</label>
      <select id="gc-language">
        <option value="ja">日本語</option>
        <option value="en">英語</option>
      </select>

      <label class="gc-lbl" for="gc-display">表示</label>
      <select id="gc-display">
        <option value="translated">訳文</option>
        <option value="original">原文</option>
      </select>
    </div>`
  injectStyles()

  const tokenInput = app.querySelector<HTMLInputElement>('#gc-token')!
  const status = app.querySelector<HTMLParagraphElement>('#gc-status')!
  const language = app.querySelector<HTMLSelectElement>('#gc-language')!
  const display = app.querySelector<HTMLSelectElement>('#gc-display')!

  tokenInput.value = token
  app.querySelector('#gc-save')!.addEventListener('click', () => h.onToken(tokenInput.value.trim()))
  const sendSettings = () => h.onSettings(language.value as Language, display.value as Display)
  language.addEventListener('change', sendSettings)
  display.addEventListener('change', sendSettings)

  return {
    setStatus: (s) => {
      status.textContent = STATUS_TEXT[s]
    },
    // value の代入では change が起きないので、Mac へ送り返さない
    setState: (s) => {
      language.value = s.language
      display.value = s.display
    },
  }
}

function injectStyles(): void {
  if (document.getElementById('gc-style')) return
  const css = `
  :root{--text:#232323;--dim:#7B7B7B;--bg:#F5F5F7;--surface:#FFF;--line:rgba(35,35,35,.12);--accent:#FEF991;color-scheme:light;}
  html,body{background:var(--bg);color:var(--text);
    font:400 16px/1.5 'Helvetica Neue',Helvetica,Arial,'Hiragino Kaku Gothic ProN','Hiragino Sans',system-ui,sans-serif;}
  .gc-root{max-width:560px;margin:0 auto;padding:32px 20px;box-sizing:border-box}
  .gc-lbl{display:block;font-size:12px;letter-spacing:1px;color:var(--dim);margin:20px 0 8px}
  .gc-row{display:flex;gap:8px}
  .gc-root input,.gc-root select{flex:1;width:100%;box-sizing:border-box;font:inherit;font-size:16px;color:var(--text);
    background:var(--surface);border:1px solid var(--line);border-radius:10px;padding:10px 12px}
  .gc-root button{font:inherit;font-size:15px;color:#232323;background:var(--accent);border:0;border-radius:10px;
    padding:10px 18px;cursor:pointer;-webkit-tap-highlight-color:transparent}
  .gc-status{margin:10px 2px 0;font-size:14px;color:var(--dim)}
  `
  const el = document.createElement('style')
  el.id = 'gc-style'
  el.textContent = css
  document.head.appendChild(el)
}
