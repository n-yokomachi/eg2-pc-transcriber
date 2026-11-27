// G2のアプリの接続先（MacのTailscaleのホスト名）を .env.local の VITE_MAC_HOST から読む。
// vite.config.ts と gen-app-json.mjs の両方から使い、ビルドと app.json で同じ値を使う。

export const PLACEHOLDER = '__MAC_HOST__'

const HOST_PATTERN = /^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*$/

/** 前後の空白と末尾のドットを除いたホスト名を返す。未設定か、スキーム・パス・ポートを含むときは例外を投げる。 */
export function macHostFrom(env) {
  const host = (env.VITE_MAC_HOST ?? '').trim().replace(/\.$/, '')
  if (!HOST_PATTERN.test(host)) {
    throw new Error(
      'g2/.env.local に VITE_MAC_HOST=<MacのTailscaleのホスト名> を書いてください。' +
        `スキームは付けません（例: VITE_MAC_HOST=my-mac.tailXXXX.ts.net）。今の値: "${env.VITE_MAC_HOST ?? ''}"`,
    )
  }
  return host
}

/** app.template.json の印をすべてホスト名に置き換える。 */
export function appJsonFrom(template, host) {
  return template.replaceAll(PLACEHOLDER, host)
}
