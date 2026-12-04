<p align="center">
  <img src="Assets/app-icon.png" width="128" alt="lisorizon-MLX アイコン">
</p>

<h1 align="center">lisorizon-MLX — Mac を守ることを優先するローカル AI</h1>

<p align="center">
  <a href="README.md">English</a> | <b>日本語</b>
</p>

<p align="center">
  自分の Mac の中で AI を動かす、macOS のネイティブアプリ。<br>
  Mac が熱くなると、AI が自分でゆっくりになります。
</p>

---

## 特徴

- **保護が優先**：チップが熱くなると AI を遅くし、熱すぎるときは一時停止する
- **熱以外も見張る**：スワップが多い、メモリがひどく足りない、電池が少ないときも一時停止する
- **いつも働く**：保護の強さは 3 段階から選べる。最低限の保護は切れない
- **チャット**：Mac の中で動く AI と話せる
- **モデル**：Hugging Face からダウンロードするか、持っているフォルダを選べる
- **ほかのアプリからも使える**：OpenAI 互換の API。この Mac の中だけで使える
- **ネイティブ**：Swift・SwiftUI・[MLX](https://github.com/ml-explore/mlx-swift) で作成。日本語と英語、ライトとダークに対応

開発中です。画像入力と道具呼び出しは、まだ使えません。

## 必要なもの

- Apple シリコンの Mac
- macOS 15 以上
- 自分でビルドするなら、Xcode（Swift 6.2 以上）と Metal Toolchain

## インストール

1. [Releases](https://github.com/Lis-louis/lisorizon-MLX/releases) から ZIP をダウンロードする
2. ZIP を開き、`lisorizon-MLX.app` を「アプリケーション」に入れる
3. アプリを開く

> Apple の公証を受けていないため、はじめて開くと macOS に止められます。
> 入手元を信頼できる場合は、**システム設定 → プライバシーとセキュリティ → このまま開く** で許可してください（[Apple の案内](https://support.apple.com/ja-jp/102445)）。
> 会社や学校が管理する Mac では、開けないことがあります。自分でビルドすることもできます。

アンインストール：アプリを終了し、ゴミ箱に入れます。ダウンロードしたモデルはモデルのフォルダに残ります
（はじめの設定では `~/Library/Application Support/lisorizon-MLX/models`）。いらなければ、このフォルダも消してください。

## 使い方

1. 「モデルをダウンロード…」を押し、`mlx-community/SmolLM-135M-Instruct-4bit` のような名前を入れる。
   モデルを持っているなら「フォルダを選ぶ…」を押す
2. モデルの横の「使う」を押す
3. メッセージを書いて「送る」を押す

Mac に対して大きすぎるモデルは選べません。「降ろす」を押すと、モデルが使っていたメモリが空きます。

## 保護

| 強さ | 遅くし始める | 一番遅くなる | 止まる | 止まるスワップ | 電池で止まる残量 |
|---|---|---|---|---|---|
| やさしい | 70℃ | 82℃ | 85℃ | 2 GB | 30% 未満 |
| **標準**（はじめの設定） | 75℃ | 85℃ | 90℃ | 4 GB | 20% 未満 |
| 速さ優先 | 88℃ | 94℃ | 95℃ | 4 GB | 10% 未満 |

- Mac の状態を約 1 秒ごとに調べる
- 止まったあとは、状態がよくなるのを待ち、ゆっくり再開する
- macOS が深刻な熱やひどいメモリ不足を知らせたときも止まる
- スワップやメモリの問題が 30 秒続くと、モデルを降ろす

### 測定の例

| | 保護なし | 標準 |
|---|---|---|
| 2 分後からのチップの温度 | 80.8℃ | **75.8℃** |
| 1 秒あたりの字句数 | 33.4 | 29.6 |

Mac 1 台、モデル 1 つ（gpt-oss 20B、11 GB）で、180 秒を 3 回ずつ測った平均です。結果は環境で変わります。

## API

「ほかのアプリから使う」をオンにすると、次のアドレスで使えます。

```
http://127.0.0.1:8081/v1
```

| パス | 働き |
|---|---|
| `GET /v1/models` | 使っているモデルを返す |
| `POST /v1/chat/completions` | 会話する（`stream` も使える） |

```sh
curl http://127.0.0.1:8081/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"こんにちは"}],"max_tokens":100}'
```

> API に合言葉はありません。オンの間は、同じ Mac のほかのアプリや利用者も使えます。

## 知っておいてほしいこと

- 熱や SSD への負担を抑えるためのアプリで、故障を防ぐ保証はありません
- チップの温度は、Apple が公開していない方法で読みます。読めないときは macOS の熱の段階で判断し、全速では動かしません
- スワップは Mac 全体の量で見ます。ほかのアプリが多く使っていると、AI が止まったままになることがあります
- 入力は 16,384 字句、返事は 8,192 字句までです
- ダウンロードには、この Mac に保存された Hugging Face のトークンが使われることがあります

## ビルド

```sh
git clone https://github.com/Lis-louis/lisorizon-MLX.git
cd lisorizon-MLX
scripts/build.sh          # はじめは数分かかる
scripts/make-app.sh       # build/lisorizon-MLX.app を作る
open build/lisorizon-MLX.app

cd Core && swift test     # テスト（AI モデルは不要）
```

アプリを作ったあと `scripts/package.sh` を実行すると、`build/dist` に ZIP ができます。

## プロジェクト構成

```
Core/                     保護の決まり、センサー、API の読み取り、テスト
Sources/LisorizonEngine/  AI と API サーバーを動かす
Sources/LisorizonApp/     アプリの画面
Sources/lisorizon-bench/  測定の道具
scripts/                  ビルドと配布用の道具
Assets/                   アイコンと lisorizon のロゴ
```

## ライセンス

**コードとロゴでライセンスが違います。** ロゴには独自の決まりがあります。

| 対象 | ライセンス |
|---|---|
| コード（`Sources/`、`Core/`、`scripts/`）とアプリのアイコン（`Assets/app-icon.png`） | [MIT License](LICENSE) |
| **lisorizon のロゴ**（`Assets/lisorizon_logo.png`） | **MIT ではなく独自ライセンス**：[ロゴの利用ガイドライン](BRAND_GUIDELINES.md#日本語) |
| アプリが使っている部品 | [それぞれのライセンス](THIRD_PARTY_LICENSES.txt)（MIT、Apache 2.0 など） |
| AI モデル | 含まれていません。条件はモデルごとに違います |

ロゴが映った画面の写真や動画は、収益化しなければ紹介できます。
ロゴについて、次のことは禁止しています。

- 取り出すこと、転載、再配布
- ほかの作品やサービスへの利用
- 商用利用
- AI の学習への利用

改変したアプリを配るときは、ロゴを消し、公式のものと間違われない名前とアイコンにしてください。
ロゴがなくてもアプリは動きます（起動画面は出ません）。

```
コード © 2026 Lis-louis（MIT License）
lisorizon ロゴ © Lis-louis（ガイドラインで認めたことを除き、すべての権利を留保）
```
