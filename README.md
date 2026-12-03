# lisorizon-MLX

Mac の中で AI を動かすアプリです。**速さより、Mac への負担を抑えることを優先します。**
A Mac app that runs AI locally and puts **protecting your Mac before speed**.

開発中です。

## できること

- チップが熱くなると、AI を自動で遅くする。さらに熱ければ止める
- スワップ・メモリ・電池も見張る。最低限の保護は切れない
- チャット、モデルのダウンロードと切り替え
- ほかのアプリから使える OpenAI 互換 API（`http://127.0.0.1:8081/v1`。この Mac の中だけ）

画像入力と道具呼び出しは、まだ使えません。

## 必要なもの

- Apple シリコンの Mac、macOS 15 以上
- 自分でビルドするなら Xcode と Metal Toolchain

## ビルド

```sh
scripts/build.sh      # ビルド（はじめは数分かかる）
scripts/make-app.sh   # build/lisorizon-MLX.app を作る
cd Core && swift test # テスト（AI は動かさない）
```

## 知っておいてほしいこと

- 熱や SSD への負担を抑えるためのもので、故障を防ぐ保証はありません
- チップの温度は、Apple が公開していない方法で読みます。読めないときは macOS の熱の段階で判断します
- スワップは Mac 全体の量で見ます。ほかのアプリが多く使っていると、AI を始められないことがあります
- 入力は 16,384、返事は 8,192 字句までです
- API に合言葉はありません。オンの間は、同じ Mac のほかのアプリや利用者も使えます。切断した相手の生成は止めます
- ダウンロードには、この Mac に保存された Hugging Face のトークンがあれば使われることがあります
- モデルの利用条件は、モデルごとに違います

## ほかの Mac で開くとき

このアプリは Apple の公証を受けていないため、はじめて開くと macOS に止められます。
入手元を確かめたうえで使う場合だけ、次の手順で許可してください。心配なときは、ソースからビルドできます。

1. アプリを一度開く（ここで止められます）
2. 「システム設定」→「プライバシーとセキュリティ」の下のほうにある「このまま開く」を押す
3. もう一度出る確認で「開く」を押す

くわしくは [Apple の案内](https://support.apple.com/ja-jp/102445) を見てください。会社や学校が管理する Mac では、開けないことがあります。

## ライセンス

| 対象 | ライセンス |
|---|---|
| コード（`Sources/`、`Core/`、`scripts/` など） | [MIT License](LICENSE) © 2026 Lis-louis |
| **lisorizon のロゴ**（`Assets/lisorizon_logo.png`） | **MIT の対象外**。転載・再配布・流用は禁止（[くわしい決まり](BRAND_GUIDELINES.md)） |
| 使っている部品 | それぞれのライセンス（[全文](THIRD_PARTY_LICENSES.txt)） |
| AI モデル | 含まれていません。条件はモデルごとに違います |

改変したアプリを配るときは、ロゴを消してください。同じ内容は、アプリの「ライセンス」でも読めます。

---

## English

A local AI chat app for Apple silicon Macs (macOS 15+) that puts protecting your Mac before speed. In development.

- Slows generation as the chip heats up, and pauses it when it gets too hot
- Also watches swap, memory pressure and battery. Basic protection can't be turned off
- Chat, model download and switching, and an OpenAI-compatible API on this Mac only (`http://127.0.0.1:8081/v1`)
- Image input and tool calls are not supported yet

Good to know:

- It aims to reduce heat and SSD wear. It does not guarantee against hardware failure
- Chip temperature is read through a non-public macOS interface. If unavailable, the system thermal state is used and generation never runs at full speed
- Swap is measured for the whole Mac, so other apps can keep the AI paused
- Limits: 16,384 prompt tokens and 8,192 output tokens
- The API has no password; other apps and users on the same Mac can use it while it is on
- Downloads may use a Hugging Face token saved on your Mac
- Models are not included, and each has its own license

The app is not notarized by Apple. After the first blocked launch, allow it in System Settings → Privacy & Security → Open Anyway ([Apple's guide](https://support.apple.com/en-us/102445)), or build from source with `scripts/build.sh` and `scripts/make-app.sh`.

### License

| What | License |
|---|---|
| Code (`Sources/`, `Core/`, `scripts/`, etc.) | [MIT License](LICENSE) © 2026 Lis-louis |
| **The lisorizon logo** (`Assets/lisorizon_logo.png`) | **Not covered by MIT.** No reposting, redistribution or reuse ([guidelines](BRAND_GUIDELINES.md)) |
| Components | Their own licenses ([full texts](THIRD_PARTY_LICENSES.txt)) |
| AI models | Not included; each has its own terms |

Remove the logo if you distribute a modified app.
