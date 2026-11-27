# G2 Captions

Macで鳴っている音声を文字に起こし、Even Realities G2のレンズに字幕として出すアプリです。英語の音声は日本語に訳して出せます。Macのメニューバーに常駐するアプリ（`mac/`）と、G2で動くEven Hubのアプリ（`g2/`）の2つでできています。

音声の取り込み、文字起こし、翻訳はすべてMacの中で行います。G2のアプリはTailscale経由でMacにWebSocketでつなぎ、字幕を受け取って表示します。

## 必要なもの

- macOS 26
- Even Realitiesのアプリ 2.2.10以降
- MacとスマホにTailscale。tailnetの設定でHTTPS証明書を有効にしておく

## セットアップ

Macのアプリを作って入れます。

```sh
cd mac
./scripts/make-signing-identity.sh   # 初回だけ。署名用の証明書を作る
./scripts/bundle.sh --install        # /Applications に G2 Captions.app を入れる
```

Macのアプリは`127.0.0.1:8790`で待ち受けます。Tailscaleから届くようにHTTPSで公開します。

```sh
tailscale serve --bg --https=443 http://127.0.0.1:8790
```

G2のアプリを作ってアップロードします。接続先はMacのTailscaleのホスト名です。`g2/src/main.ts`の`WS_URL`と`g2/app.json`の`whitelist`を自分のMacのホスト名に合わせてから作ります。

```sh
cd g2
npm install
npm run build
npm run pack      # g2-captions.ehpk を作る
evenhub upload
```

## トークン

G2のアプリはトークンでMacに接続します。トークンはメニューバーのG2 Captionsから開く設定の画面の「接続」にあります。スマホのEven RealitiesのアプリでG2 Captionsを開き、トークンを貼り付けて保存します。トークンが違うと、スマホの画面に「接続できません。トークンを確認してください」と出ます。

## 表示

レンズの画面は上下2つの枠に分かれています。上の枠には確定した字幕のうち新しい数行を出し、下の枠には話している途中の文を出します。グラスをタップすると一時停止と再開を切り替えられ、ダブルタップでアプリを閉じます。

## プライバシー

音声と字幕はどこにも保存しません。ログにも書きません。
