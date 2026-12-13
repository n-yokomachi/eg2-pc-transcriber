<div align="center">

<h1>G2 Captions</h1>
<p>Macで流れる音声をEven Realities G2の字幕にする。</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-26-000000" alt="macOS 26">
    <img src="https://img.shields.io/badge/Swift-6.2-f05138" alt="Swift 6.2">
    <img src="https://img.shields.io/badge/TypeScript-5.7-3178c6" alt="TypeScript 5.7">
    <img src="https://img.shields.io/badge/Even%20Hub%20SDK-0.0.16-4a4a4a" alt="Even Hub SDK 0.0.16">
    <img src="https://img.shields.io/badge/Tailscale-serve-242424" alt="Tailscale serve">
  </p>

</div>

[English](README.md) | 日本語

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

G2のアプリはMacのTailscaleのホスト名につなぎます。自分のMacのホスト名はMacのアプリの設定画面の「接続」の「接続先」に出ます。ターミナルでは`tailscale status --json`の`Self.DNSName`で調べられます。末尾のドットは除きます。

```sh
/Applications/Tailscale.app/Contents/MacOS/Tailscale status --json | grep -m1 '"DNSName"'
```

調べたホスト名を`g2/.env.local`に書きます。`https://`や`wss://`は付けません。このファイルはgitに入りません。

```sh
echo 'VITE_MAC_HOST=my-mac.tailXXXX.ts.net' > g2/.env.local
```

G2のアプリを作ります。`npm run build`はこの値を接続先として埋め込みます。`npm run pack`は`app.template.json`からEven Hubの許可リストにこの値を入れた`app.json`を作り、パッケージにまとめます。`VITE_MAC_HOST`がなければどちらも止まります。

```sh
cd g2
npm install
npm run build
npm run pack      # app.json と g2-captions.ehpk を作る
```

初回だけEven Hubにログインしてアプリを作ります。`login`はパスワードを聞くので、ターミナルで手で実行します。`create`では`--name`と`--tagline`が必須です。

```sh
npx evenhub login
npx evenhub create g2-captions.ehpk --name "G2 Captions" --tagline "Macの音声をG2に字幕で出す"
```

2回目以降は`app.template.json`の`version`を上げてから`npm run build`と`npm run pack`をやり直し、新しい版をアップロードします。同じ版はアップロードできません。

```sh
npx evenhub upload g2-captions.ehpk -m "変更内容"
```

テスト配布するときは、版をbetaのチャンネルに出してテスターを招待します。

```sh
npx evenhub promote 0.1.0 --to beta
npx evenhub testers add tester@example.com
```

## トークン

G2のアプリはトークンでMacに接続します。トークンはメニューバーのG2 Captionsから開く設定の画面の「接続」にあります。スマホのEven RealitiesのアプリでG2 Captionsを開き、トークンを貼り付けて保存します。トークンが違うと、スマホの画面に「接続できません。トークンを確認してください」と出ます。

## 表示

レンズの画面は上下2つの枠に分かれています。上の枠には確定した字幕のうち新しい数行を出し、下の枠には話している途中の文を出します。グラスをタップすると一時停止と再開を切り替えられ、ダブルタップでアプリを閉じます。

## プライバシー

音声と字幕はどこにも保存しません。ログにも書きません。
