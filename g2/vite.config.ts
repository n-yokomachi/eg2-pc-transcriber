import { defineConfig, loadEnv } from 'vite'
import { macHostFrom } from './scripts/mac-host.mjs'

export default defineConfig(({ command, mode }) => {
  // 接続先のないビルドは使えないので、ビルドと開発用サーバーでは VITE_MAC_HOST がなければ止める。テストでは読まない
  if (command === 'build' || mode === 'development') macHostFrom(loadEnv(mode, process.cwd(), 'VITE_'))
  return {
    base: './', // パッケージ(.ehpk)がルート以外から配信されてもアセット解決できるように
    server: { host: true, port: 5173 },
    build: { target: 'esnext' },
  }
})
