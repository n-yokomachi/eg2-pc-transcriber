/// <reference types="vite/client" />

interface ImportMetaEnv {
  /** MacのTailscaleのホスト名。g2/.env.local に書き、vite.config.ts が設定されていることを確認する */
  readonly VITE_MAC_HOST: string
  readonly VITE_DEV_TOKEN?: string
}
