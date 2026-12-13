<div align="center">

<h1>G2 Captions</h1>
<p>Live captions of your Mac's audio on Even Realities G2.</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-26-000000" alt="macOS 26">
    <img src="https://img.shields.io/badge/Swift-6.2-f05138" alt="Swift 6.2">
    <img src="https://img.shields.io/badge/TypeScript-5.7-3178c6" alt="TypeScript 5.7">
    <img src="https://img.shields.io/badge/Even%20Hub%20SDK-0.0.16-4a4a4a" alt="Even Hub SDK 0.0.16">
    <img src="https://img.shields.io/badge/Tailscale-serve-242424" alt="Tailscale serve">
  </p>

</div>

English | [日本語](README.ja.md)

G2 Captions transcribes the audio playing on your Mac and shows it as captions on the lenses of Even Realities G2. English audio can be translated into Japanese. It consists of two apps: a menu bar app for the Mac (`mac/`) and an Even Hub app that runs on G2 (`g2/`).

Audio capture, transcription and translation all run on the Mac. The G2 app connects to the Mac over WebSocket through Tailscale, receives the captions and displays them.

The app's UI is currently in Japanese only. This README gives the Japanese labels with English translations.

## Requirements

- macOS 26
- Even Realities app 2.2.10 or later
- Tailscale on the Mac and the phone, with HTTPS certificates enabled in your tailnet settings

## Setup

Build and install the Mac app.

```sh
cd mac
./scripts/make-signing-identity.sh   # First time only. Creates a code signing certificate
./scripts/bundle.sh --install        # Installs G2 Captions.app into /Applications
```

The Mac app listens on `127.0.0.1:8790`. Expose it over HTTPS so that it can be reached through Tailscale.

```sh
tailscale serve --bg --https=443 http://127.0.0.1:8790
```

The G2 app connects to your Mac's Tailscale hostname. The Mac app shows the hostname under 接続 (Connection) > 接続先 (Address) in its settings window. In a terminal, you can find it in `Self.DNSName` of `tailscale status --json`. Drop the trailing dot.

```sh
/Applications/Tailscale.app/Contents/MacOS/Tailscale status --json | grep -m1 '"DNSName"'
```

Write the hostname to `g2/.env.local`, without `https://` or `wss://`. This file is not tracked by git.

```sh
echo 'VITE_MAC_HOST=my-mac.tailXXXX.ts.net' > g2/.env.local
```

Build the G2 app. `npm run build` embeds this value as the connection address. `npm run pack` generates `app.json` from `app.template.json` with this value in the Even Hub allowlist, and packages the app. Both commands stop if `VITE_MAC_HOST` is not set.

```sh
cd g2
npm install
npm run build
npm run pack      # Creates app.json and g2-captions.ehpk
```

The first time, log in to Even Hub and create the app. `login` asks for your password, so run it yourself in a terminal. `create` requires `--name` and `--tagline`.

```sh
npx evenhub login
npx evenhub create g2-captions.ehpk --name "G2 Captions" --tagline "Captions of your Mac's audio on G2"
```

For later releases, bump `version` in `app.template.json`, run `npm run build` and `npm run pack` again, and upload the new version. You cannot upload the same version twice.

```sh
npx evenhub upload g2-captions.ehpk -m "What changed"
```

To distribute a test build, promote the version to the beta channel and invite testers.

```sh
npx evenhub promote 0.1.0 --to beta
npx evenhub testers add tester@example.com
```

## Token

The G2 app connects to the Mac with a token. Open the settings from G2 Captions in the menu bar, and find the token under 接続 (Connection). On your phone, open G2 Captions in the Even Realities app, paste the token and save it. If the token is wrong, the phone shows 「接続できません。トークンを確認してください」 (Cannot connect. Check your token).

## Display

The lens screen is split into two areas, top and bottom. The top area shows the latest few lines of finalized captions, and the bottom area shows the sentence that is still being spoken. Tap the glasses to pause or resume, and double-tap to close the app.

## Privacy

Audio and captions are never saved and never written to logs.
