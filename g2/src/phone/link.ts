import type { Status } from './ui'

/** スマホに出す接続の状態。state が届いて初めて connected にする */
export type PhoneStatus = 'connecting' | 'connected' | 'closed' | 'rejected'

export interface Link {
  phone: PhoneStatus
  /** ソケットは開いたが state がまだ届いていない */
  awaitingState: boolean
}

export const INITIAL_LINK: Link = { phone: 'closed', awaitingState: false }

/** state が届く前にソケットが閉じたらトークンが通らなかったとみなし、次の state までその表示を残す */
export function linkOnStatus(prev: Link, s: Status): Link {
  const rejected = prev.phone === 'rejected'
  switch (s) {
    case 'open':
      return { phone: rejected ? 'rejected' : 'connecting', awaitingState: true }
    case 'connecting':
      return { phone: rejected ? 'rejected' : 'connecting', awaitingState: false }
    case 'closed':
      return { phone: rejected || prev.awaitingState ? 'rejected' : 'closed', awaitingState: false }
  }
}

export function linkOnState(): Link {
  return { phone: 'connected', awaitingState: false }
}
