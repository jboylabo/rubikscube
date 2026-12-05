# Metal × NitroUI Rubik's Cube

[NitroUI](https://github.com/margelo/nitro-ui)（React で書いた UI をネイティブ UIKit ビューとして描画するフレームワーク）のアプリです。
回転するルービックキューブを **Metal で直接描画**して表示し、JS 側の UI（スライダーとボタン）から速度と一時停止を操作します。
操作は [e2e](https://e2e.com) の iOS テストで自動確認しています。

<img src="docs/images/screenshot.png" width="300" alt="アプリのスクリーンショット">

- 3×3×3 = 27 個のキューブレットを、インスタンス描画（1 回の draw call）で描きます。
- 4x MSAA、角丸ステッカー、Blinn-Phong ライティングに対応しています。
- 画面に表示する指標:
  - 描画 FPS
  - GPU 時間（ms）
  - JS の rAF 回数（JS スレッドの応答性）

## 動かし方

前提: macOS、Xcode 27 以上（iOS シミュレータ入り）、Bun 1.4.3 以上

```sh
bun install
bun run start        # dev server（http://localhost:8081）を起動
bun run ios          # 別ターミナルで。ビルドして起動中のシミュレータで開く
```

Debug ビルドのアプリは JS バンドルを dev server から読みます。
dev server を起動していないと、アプリには「Dev Server Error」が出ます。

## 仕組み: どうやってキューブが描画・表示されているか

```
┌─────────────── JS（React / NitroUI） ───────────────┐
│ src/App.tsx                                         │
│   <RubiksCubeView speed paused onStats layout />    │
│   <Slider>（View + PanGestureRecognizer）           │
│   <LiquidGlassView>（TapGestureRecognizer）         │
└──────────────┬──────────────────────▲───────────────┘
   prop の setter（同期）│                      │ onStats(fps, gpuMs)（約 1 秒ごと）
┌──────────────▼──────────────────────┴───────────────┐
│ Nitro Modules（JSI で JS ↔ Swift を直接呼ぶ）        │
│ Modules/RubiksCube/src/specs/NativeRubiksCubeView.nitro.ts │
└──────────────┬──────────────────────────────────────┘
┌──────────────▼──────── Swift / UIKit ───────────────┐
│ HybridNativeRubiksCubeView  … 値を渡すだけ             │
│   └ RubiksCubeMetalView（UIView, layer = CAMetalLayer）│
│        CADisplayLink（最大 120Hz）で毎フレーム:        │
│          角度を進める → RubiksCubeRenderer.render()   │
│                         └ Metal → drawable に present │
└─────────────────────────────────────────────────────┘
```

### 1. JS とネイティブのつなぎ（Nitro Modules）

- `Modules/RubiksCube/src/specs/NativeRubiksCubeView.nitro.ts` で、ネイティブビューの型（`speed`、`paused`、`onStats`）を宣言しています。
- `bun run nitro-ui prepare` を実行すると、nitrogen がこの宣言から C++ と Swift のブリッジを生成します。
- `Modules/RubiksCube/src/RubiksCubeView.ts` で、`registerView` を使って React コンポーネントとして登録しています。
  props が変わると、生成された setter から Swift のプロパティが**同期的に**書き換わります。
  NitroUI の JS はメインスレッドで動くので、スレッドをまたぐ必要がありません。
- 逆方向の `onStats` は Swift から JS のコールバックを `callSync` で呼びます。

### 2. 描画ループはネイティブ側だけで回る

`RubiksCubeMetalView` は `layerClass` に `CAMetalLayer` を使う普通の `UIView` です。
NitroUI のレイアウト（Yoga）が決めたフレームにそのまま置かれます。

- **ループ**: ウィンドウに載っていて一時停止していない間だけ、`CADisplayLink` が回ります。
  JS はフレームごとに何もしません。値を書き換えるだけで、次のフレームから反映されます。
  そのため、描画が JS の負荷に引きずられません。
- **回転**: 経過時間 `dt` × 基準角速度 × `speed` で X 軸と Y 軸の角度を進めます。
  `dt` の上限を 0.1 秒にして、フレーム落ちしたときに角度が飛ばないようにしています。
- **計測**: GPU 完了ハンドラから `gpuEndTime - gpuStartTime` を集計し、約 1 秒ごとに FPS と平均 GPU 時間を JS に通知します。

### 3. Metal での描画（`RubiksCubeRenderer.swift` / `RubiksCubeShaders.swift`）

| 段階 | 内容 |
| --- | --- |
| 初期化（1 回だけ） | MSL ソースを `makeLibrary(source:)` で実行時にコンパイルします（SwiftPM が `.metal` をリンクしないため）。パイプライン、深度ステート、頂点・インデックス・インスタンスのバッファを作り、`RubiksCubeGPU.shared` で使い回します。 |
| ジオメトリ | 単位立方体 1 個（24 頂点 / 36 インデックス）と、27 個分のインスタンスデータ（位置オフセットと 6 面の色）を持ちます。外を向いている面だけが標準配色のステッカー色を持ちます。 |
| 頂点シェーダ | キューブレットの座標を `cubeletScale = 0.94` で縮めて隙間を作り、オフセット → モデル回転 → ビュー・射影の順に変換します。 |
| フラグメントシェーダ | 角丸矩形の SDF でステッカーの形を切り抜き、`fwidth` でふちをなめらかにします。そのうえで、環境光・拡散光・鏡面反射（Blinn-Phong）・補助光で陰影を付けます。 |
| 出力 | 4x MSAA の memoryless テクスチャに描き、`CAMetalLayer` の drawable へ resolve して `present` します。 |
| 詰まり対策 | GPU で同時に処理するフレームはセマフォで最大 2 枚に抑えます。`wait(timeout: .now())` を使い、GPU が詰まっていたらそのフレームを飛ばします。メインスレッドは止めません。 |

Flutter 版は `CVPixelBuffer` → `FlutterTexture` を経由して Flutter が描き直す方式でした。
NitroUI 版は **UIKit ビューそのものに直接 present する**ので、コピーも再合成もありません。

## テスト（e2e）

```sh
bun run test:e2e       # 推奨。CLI は Node.js 上で動く
bun run test:e2e:bun   # Bun ランタイムで実行する（mobile は e2e 公式では未検証。手元では成功している）
```

- 設定は `e2e.config.ts` にあります。
  - 対象は `iPhone 18 Pro` シミュレータに固定しています。
  - dev server が止まっていれば自動で起動し、起動済みならそれを使います。
- テスト本体は `tests/controls.e2e.ts` です。
  - スライダーを右端までドラッグすると ×5.0、左端までだと ×0.0 になることを確かめます。
  - 一時停止ボタンをタップすると「再開」表示になることを確かめます。
  - 一時停止中にタップすると「一時停止」表示に戻ることを確かめます。

## なぜテストを書いたことで「スライダーやボタンが動かない」問題を解決できたのか

詳しい調査記録は [docs/e2e-investigation.md](docs/e2e-investigation.md) にあります。

### 問題

自動操作ツールからは、スライダーとボタンを操作できないように見えていました。
Flutter 版でも同じことが起き、JS とネイティブのブリッジが原因ではないかと疑っていました。

### テストを書く過程でわかったこと

テストを書くには、まずアプリの画面が e2e（内部では agent-device と XCTest）からどう見えるかを確かめる必要があります。
アクセシビリティツリーを取り出すと、次のようになっていました。

```
@e1 [application] "rubikscube"
  @e9  [text] "回転スピード"
  @e10 [text] "×1.0"
  @e11 [text] "❚❚ 一時停止"     ← button ではなく、ただの文字
                               ← スライダーはどこにもない
```

次に、そのラベルの座標を実際にタップしたりドラッグしたりしてみました。

| 操作 | 結果 |
| --- | --- |
| 「❚❚ 一時停止」の位置をタップ | 「▶︎ 再開」に変わり、描画が止まった |
| スライダーの位置を横にスワイプ | ×1.0 → ×3.2 に変わった |

ここから次のことがはっきりしました。

1. **アプリ自体は壊れていません。ブリッジも正常です。**
   タッチ → NitroUI のジェスチャー → React の state → Nitro の setter → Metal の描画、の流れは最後まで動いていました。
2. **本当の原因は、アクセシビリティ情報がないことでした。**
   - NitroUI 0.3.0 の `View` / `LiquidGlassView` には、`accessibilityRole`、`accessibilityLabel`、`testID` にあたる prop がありません。
   - `View` と `GestureRecognizer` で作った自作の部品は、iOS からは「ボタン」や「スライダー」に見えません。
   - 自動操作ツールは、アクセシビリティツリーの role や ID を手がかりに要素を探します。そのため、操作対象として見つけられませんでした。
   - Flutter でも、`Semantics` を付けていない自作の部品は同じように見えません。同じ構造の問題だと考えています（推測で、検証はしていません）。

### その結果

- 原因が「操作できない」ではなく「見つけられない」だとわかったので、テストでは次のように操作しています。
  - ボタン: 文字 (`getByText`) を押します。
  - スライダー: 隣のラベルの `boundingBox()` から位置を計算して `swipe` します。
- こうして、スライダーとボタンが実際に機能することを**自動で何度でも確かめられる**ようになりました。
  今後ジェスチャーやブリッジを壊す変更をしたら、テストが落ちて気づけます。
- 副次的に、e2e がツリーを読み取っている間は描画 FPS と JS の rAF が 60 → 11〜13 に落ちることもわかりました。
  NitroUI では JS も CADisplayLink もメインスレッドで動くためです。

なお、アプリのコードは何も変えていません。テストを書く過程で原因の切り分けと検証ができた、というのが正確なところです。

### 今後の改善

アクセシビリティ情報をアプリ側から出せば、座標の計算がいらなくなります。
`getByRole('button')`、`getByTestId(...)`、AI エージェント（`agent.act`）で素直に操作できるようになり、VoiceOver にも対応できます。

- `bun patch nitro-ui-renderer` で `View` に `accessibilityRole`、`accessibilityLabel`、`testID` を追加し、`accessibilityTraits` と `accessibilityIdentifier` に反映する
- または、スライダーとボタンを `UISlider` / `UIButton` を包んだアプリ内のネイティブビュー（`Modules/`）に置き換える

## ディレクトリ構成

```
src/
  App.tsx                 画面（キューブ、統計、スライダー、一時停止ボタン）
  Slider.tsx              View + PanGestureRecognizer で作った自作スライダー
Modules/RubiksCube/       アプリ内の Nitro モジュール（iOS 専用）
  src/specs/*.nitro.ts    ネイティブビューの型宣言（nitrogen の入力）
  src/RubiksCubeView.ts   React コンポーネントとして登録する
  ios/HybridNativeRubiksCubeView.swift  JS から生成・更新されるビュー
  ios/RubiksCubeMetalView.swift         CAMetalLayer と CADisplayLink の描画ループ
  ios/RubiksCubeRenderer.swift          Metal のリソースと 1 フレームの描画
  ios/RubiksCubeShaders.swift           MSL シェーダ（実行時にコンパイル）
tests/controls.e2e.ts     スライダーとボタンの e2e テスト
e2e.config.ts             e2e の設定
docs/e2e-investigation.md 操作できなかった原因の調査記録
ios/ android/             ネイティブプロジェクト
```
