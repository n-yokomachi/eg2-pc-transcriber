import { describe, expect, test } from 'vitest'
import { helloMsg, parseServerMessage, setPausedMsg, setSettingsMsg } from './protocol'

const st = (o: object = {}) =>
  JSON.stringify({ type: 'state', language: 'en', display: 'original', running: true, paused: false, ...o })

describe('parseServerMessage', () => {
  test('parses caption and state, rejects others', () => {
    expect(parseServerMessage('{"type":"caption","final":["a"],"partial":"b"}')).toEqual({ type: 'caption', final: ['a'], partial: 'b' })
    expect(parseServerMessage(st())?.type).toBe('state')
    expect(parseServerMessage('{"type":"other"}')).toBeNull()
    expect(parseServerMessage('nope')).toBeNull()
    expect(parseServerMessage('null')).toBeNull()
    expect(parseServerMessage('[]')).toBeNull()
  })
  test('rejects extra keys, wrong types and unknown values', () => {
    expect(parseServerMessage('{"type":"caption","final":["a"],"partial":"b","x":1}')).toBeNull()
    expect(parseServerMessage('{"type":"caption","final":"a","partial":"b"}')).toBeNull()
    expect(parseServerMessage('{"type":"caption","final":[1],"partial":"b"}')).toBeNull()
    expect(parseServerMessage('{"type":"caption","final":[]}')).toBeNull()
    expect(parseServerMessage(st({ x: 1 }))).toBeNull()
    expect(parseServerMessage(st({ language: 'fr' }))).toBeNull()
    expect(parseServerMessage(st({ display: 'both' }))).toBeNull()
    expect(parseServerMessage(st({ running: 'yes' }))).toBeNull()
    expect(parseServerMessage(st({ paused: 0 }))).toBeNull()
  })
})

describe('client messages', () => {
  test('have the exact key sets', () => {
    expect(JSON.parse(helloMsg('t'))).toEqual({ type: 'hello', token: 't' })
    expect(JSON.parse(setSettingsMsg('ja', 'translated'))).toEqual({ type: 'setSettings', language: 'ja', display: 'translated' })
    expect(JSON.parse(setPausedMsg(true))).toEqual({ type: 'setPaused', paused: true })
  })
})
