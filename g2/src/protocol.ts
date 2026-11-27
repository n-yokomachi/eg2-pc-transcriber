export type Language = 'ja' | 'en'
export type Display = 'translated' | 'original'

export interface StateMsg {
  type: 'state'
  language: Language
  display: Display
  running: boolean
  paused: boolean
}

export interface CaptionMsg {
  type: 'caption'
  final: string[]
  partial: string
}

const isLanguage = (v: unknown): v is Language => v === 'ja' || v === 'en'
const isDisplay = (v: unknown): v is Display => v === 'translated' || v === 'original'

function hasExactKeys(o: Record<string, unknown>, keys: string[]): boolean {
  const actual = Object.keys(o)
  return actual.length === keys.length && keys.every((k) => k in o)
}

export function parseServerMessage(raw: string): StateMsg | CaptionMsg | null {
  let v: unknown
  try {
    v = JSON.parse(raw)
  } catch {
    return null
  }
  if (typeof v !== 'object' || v === null || Array.isArray(v)) return null
  const o = v as Record<string, unknown>
  if (o.type === 'caption') {
    if (!hasExactKeys(o, ['type', 'final', 'partial'])) return null
    if (!Array.isArray(o.final) || !o.final.every((s) => typeof s === 'string')) return null
    if (typeof o.partial !== 'string') return null
    return { type: 'caption', final: o.final as string[], partial: o.partial }
  }
  if (o.type === 'state') {
    if (!hasExactKeys(o, ['type', 'language', 'display', 'running', 'paused'])) return null
    if (!isLanguage(o.language) || !isDisplay(o.display)) return null
    if (typeof o.running !== 'boolean' || typeof o.paused !== 'boolean') return null
    return { type: 'state', language: o.language, display: o.display, running: o.running, paused: o.paused }
  }
  return null
}

export const helloMsg = (token: string): string => JSON.stringify({ type: 'hello', token })
export const setSettingsMsg = (language: Language, display: Display): string =>
  JSON.stringify({ type: 'setSettings', language, display })
export const setPausedMsg = (paused: boolean): string => JSON.stringify({ type: 'setPaused', paused })
