import { measureTextWrap } from '@evenrealities/pretext'

export interface Box {
  x: number
  y: number
  width: number
  height: number
  innerWidth: number
  maxLines: number
}

const SCREEN_WIDTH = 576
const SCREEN_HEIGHT = 288
export const BORDER = 1
export const PADDING = 8
const INSET = BORDER + PADDING
// measureTextWrap の height から求めた1行の高さ（実測 27px）
const LINE_HEIGHT = measureTextWrap('あ', SCREEN_WIDTH).height

const PARTIAL_LINES = 2
const PARTIAL_HEIGHT = PARTIAL_LINES * LINE_HEIGHT + 2 * INSET
const FINAL_HEIGHT = SCREEN_HEIGHT - PARTIAL_HEIGHT

const innerWidth = SCREEN_WIDTH - 2 * INSET
const linesIn = (height: number): number => Math.floor((height - 2 * INSET) / LINE_HEIGHT)

/** 確定した字幕の箱（上） */
export const FINAL_BOX: Box = {
  x: 0,
  y: 0,
  width: SCREEN_WIDTH,
  height: FINAL_HEIGHT,
  innerWidth,
  maxLines: linesIn(FINAL_HEIGHT),
}

/** 途中の字幕の箱（下の2行） */
export const PARTIAL_BOX: Box = {
  x: 0,
  y: FINAL_HEIGHT,
  width: SCREEN_WIDTH,
  height: PARTIAL_HEIGHT,
  innerWidth,
  maxLines: PARTIAL_LINES,
}

/** 行数が maxLines に入るまで先頭から文字を削った末尾を返す */
export function fitTail(
  text: string,
  innerWidth: number,
  maxLines: number,
  measure: (t: string) => number = (t) => measureTextWrap(t, innerWidth).lineCount,
): string {
  const chars = Array.from(text)
  const tail = (from: number): string => chars.slice(from).join('')
  if (measure(text) <= maxLines) return text
  // 削る文字数が増えるほど行数は単調に減るので二分探索する
  let lo = 0 // 入らない
  let hi = chars.length // 空文字は入る
  while (hi - lo > 1) {
    const mid = (lo + hi) >> 1
    if (measure(tail(mid)) <= maxLines) hi = mid
    else lo = mid
  }
  return tail(hi)
}
