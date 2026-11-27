// app.template.json の __MAC_HOST__ を .env.local の VITE_MAC_HOST で置き換えて app.json を作る。
// Even Hubの許可リストはスキームを含む完全なオリジンが必要で、ワイルドカードを書けないので、パッケージを作る前に生成する。
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { loadEnv } from 'vite'
import { appJsonFrom, macHostFrom } from './mac-host.mjs'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
// vite build と同じ production のモードで読み、ビルドに埋め込んだ接続先と揃える
const host = macHostFrom(loadEnv('production', root, 'VITE_'))
const template = readFileSync(join(root, 'app.template.json'), 'utf8')
writeFileSync(join(root, 'app.json'), appJsonFrom(template, host))
console.log(`app.json を生成しました（接続先: ${host}）`)
