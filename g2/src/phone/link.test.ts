import { describe, expect, test } from 'vitest'
import { INITIAL_LINK, linkOnState, linkOnStatus, type Link } from './link'

const run = (events: Array<'connecting' | 'open' | 'closed' | 'state'>, from: Link = INITIAL_LINK): Link =>
  events.reduce((l, e) => (e === 'state' ? linkOnState() : linkOnStatus(l, e)), from)

describe('link', () => {
  test('open is not connected until a state arrives', () => {
    expect(run(['connecting', 'open']).phone).toBe('connecting')
    expect(run(['connecting', 'open', 'state']).phone).toBe('connected')
  })
  test('closed before any state means the token was rejected', () => {
    expect(run(['connecting', 'open', 'closed']).phone).toBe('rejected')
  })
  test('rejection stays while retrying until a state arrives', () => {
    expect(run(['connecting', 'open', 'closed', 'connecting']).phone).toBe('rejected')
    expect(run(['connecting', 'open', 'closed', 'connecting', 'open']).phone).toBe('rejected')
    expect(run(['connecting', 'open', 'closed', 'connecting', 'open', 'state']).phone).toBe('connected')
  })
  test('socket that never opened is a plain disconnect', () => {
    expect(run(['connecting', 'closed']).phone).toBe('closed')
  })
  test('closing after a state is a plain disconnect', () => {
    expect(run(['connecting', 'open', 'state', 'closed']).phone).toBe('closed')
    expect(run(['connecting', 'open', 'state', 'closed', 'connecting']).phone).toBe('connecting')
  })
})
