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
- モデルの利用条件は、モデルごとに違います

## ほかの Mac で開くとき

このアプリには Apple の署名がないため、はじめて開くと macOS に止められます。
自分で確かめたうえで使う場合だけ、許可してください。心配なときは、ソースからビルドできます。

## ライセンス

[MIT License](LICENSE)。使っている部品のライセンスは [THIRD_PARTY_LICENSES.txt](THIRD_PARTY_LICENSES.txt) にあります。
AI モデルは含まれていません。
