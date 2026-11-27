import { measureTextWrap } from '@evenrealities/pretext'
import { describe, expect, test } from 'vitest'
import { FINAL_BOX, PARTIAL_BOX, fitTail } from './layout'

describe('layout', () => {
  test('fitTail keeps the end of a long final', () => {
    const measure = (t: string) => Math.ceil(t.length / 10) // 10文字で1行
    const out = fitTail('あ'.repeat(95) + 'おわり', 100, 3, measure)
    expect(out.endsWith('おわり')).toBe(true)
    expect(measure(out)).toBeLessThanOrEqual(3)
  })
  test('fitTail returns short text unchanged', () => {
    expect(fitTail('abc', 100, 3, (t) => Math.ceil(t.length / 10))).toBe('abc')
  })
  test('real font: FINAL_BOX holds its maxLines of Japanese', () => {
    const t = fitTail('今日は来週のリリースについて確認します。'.repeat(20), FINAL_BOX.innerWidth, FINAL_BOX.maxLines)
    expect(measureTextWrap(t, FINAL_BOX.innerWidth).lineCount).toBeLessThanOrEqual(FINAL_BOX.maxLines)
  })
  test('PARTIAL_BOX is two lines, below FINAL_BOX, within 576x288', () => {
    expect(PARTIAL_BOX.maxLines).toBe(2)
    expect(PARTIAL_BOX.y).toBeGreaterThanOrEqual(FINAL_BOX.y + FINAL_BOX.height)
    for (const b of [FINAL_BOX, PARTIAL_BOX]) {
      expect(b.x + b.width).toBeLessThanOrEqual(576)
      expect(b.y + b.height).toBeLessThanOrEqual(288)
      expect(b.innerWidth).toBeLessThan(b.width)
    }
  })
})
