import { describe, expect, test } from 'vitest'
import { appJsonFrom, macHostFrom } from './mac-host.mjs'

describe('macHostFrom', () => {
  test('returns the trimmed host name', () => {
    expect(macHostFrom({ VITE_MAC_HOST: ' my-mac.tailXXXX.ts.net ' })).toBe('my-mac.tailXXXX.ts.net')
  })
  test('drops a trailing dot as in DNSName', () => {
    expect(macHostFrom({ VITE_MAC_HOST: 'my-mac.tailXXXX.ts.net.' })).toBe('my-mac.tailXXXX.ts.net')
  })
  test('rejects a missing or empty value', () => {
    expect(() => macHostFrom({})).toThrow(/VITE_MAC_HOST/)
    expect(() => macHostFrom({ VITE_MAC_HOST: '  ' })).toThrow(/VITE_MAC_HOST/)
  })
  test('rejects a scheme, a path or a port', () => {
    expect(() => macHostFrom({ VITE_MAC_HOST: 'wss://my-mac.tailXXXX.ts.net' })).toThrow(/VITE_MAC_HOST/)
    expect(() => macHostFrom({ VITE_MAC_HOST: 'my-mac.tailXXXX.ts.net/' })).toThrow(/VITE_MAC_HOST/)
    expect(() => macHostFrom({ VITE_MAC_HOST: 'my-mac.tailXXXX.ts.net:443' })).toThrow(/VITE_MAC_HOST/)
  })
})

describe('appJsonFrom', () => {
  test('replaces every placeholder with the host', () => {
    const template = JSON.stringify({ whitelist: ['https://__MAC_HOST__', 'wss://__MAC_HOST__'] })
    expect(JSON.parse(appJsonFrom(template, 'my-mac.tailXXXX.ts.net'))).toEqual({
      whitelist: ['https://my-mac.tailXXXX.ts.net', 'wss://my-mac.tailXXXX.ts.net'],
    })
  })
})
