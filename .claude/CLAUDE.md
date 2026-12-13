# prremote — 開発メモ

## 初回セットアップ

```bash
bundle install
rake setup      # pre-push フックをインストール（bundle check + rubocop を自動実行）
```

## リリース手順

バージョンは **リポジトリルートの `VERSION` ファイルのみ**で管理。
`runtime/CMakeLists.txt` と `lib/prremote/version.rb` は両方とも `VERSION` から読み込む。

```bash
# 1. VERSION ファイルを編集（例: 0.1.5）
# 2. CHANGELOG.md の [Unreleased] セクションをバージョン番号と日付に確定
#    例: ## [0.1.5] - 2026-05-23
# 3. README.md の version コマンド出力例のバージョン番号を更新
# 4. Gemfile.lock を更新
bundle install

# 5. ローカルキャッシュにビルドを配置
cd runtime/
rake cache     # ビルド（pico + picow + esp32）→ ~/.prremote/runtime/ にコピー
# 注: esp32 ビルドには ESP-IDF v5.3 が必要（デフォルト ~/sources/esp/esp-idf、
#     submodule ではない。セットアップ手順は README.md の Development 参照。
#     別の場所なら IDF_PATH で指定）

# 6. runtime タグを push → CI（.github/workflows/ci.yml）が全ボードをビルドし、
#    リリースノートを CHANGELOG.md の該当バージョン節から取って publish まで自動実行
#    （手順 2 で CHANGELOG を確定させていることが前提）
cd ..
git tag runtime-X.X.X
git push origin main runtime-X.X.X
# フォールバック（CI が使えないとき）: cd runtime && rake release → draft を手動 publish
#   （既にリリースが存在する場合、CI は資産アップロードだけやり直す・冪等）

# 7. CI のリリースが publish されたら、配布物の SHA256 を gem に固定してコミット
bundle exec rake checksums:update   # runtime-X.X.X と mrbc-<MRUBY_VERSION> の資産を取得 → SHA256SUMS を更新
git add SHA256SUMS && git commit -m "Pin SHA256 of runtime-X.X.X assets"
git push origin main

# 8. テスト
bundle exec rake test

# 9. gem ビルド（SHA256SUMS に全資産が無いと rake checksums:check で止まる）
bundle exec rake gem            # pkg/prremote-X.X.X.gem が生成される

# 10. RubyGems.org に push（MFA 有効のため OTP が必要）
gem push pkg/prremote-X.X.X.gem --otp <認証アプリの6桁コード>
```

`vX.X.X` タグは廃止（`runtime-X.X.X` タグがリリースと1:1で対応しており、
将来の参照はそちらで足りるため）。

---

## 設計方針

### ランタイム（`runtime/src/`）の層別方針

#### プラットフォーム抽象（`prr_platform.h`）
- シリアルプロトコル本体 `runtime.c` はプラットフォーム中立。
  ボード固有部は `platform_pico.c`（pico-sdk）と `esp32/main/platform_esp32.c`（ESP-IDF）が実装。
- ESP32 ビルドは `runtime/esp32/` の ESP-IDF プロジェクト（v5.3、vendored しない）。
  C バインディングは `esp32/main/bindings_esp32.c` が `bindings.c` と同名・同シグネチャで実装し、
  Ruby 層（`hw_wrap.rb`, `lcd_wrap.rb`）は両ビルドで共有する。
- **ESP32-C6 は別ファイル**: `runtime/esp32c6/main/bindings_esp32c6.c` が独自に C バインディングを持つ
  （`bindings_esp32.c` を共有しない）。`hw_wrap.rb` から呼ぶ `_xxx` を足す・変えるときは
  `bindings.c` / `bindings_esp32.c` / `bindings_esp32c6.c` の **3 ファイル**を揃えること
  （`grep -rln '"_i2c_init"' runtime --exclude-dir=build` で登録箇所を確認できる）。
  登録漏れは `test/binding_parity_test.rb`（`rake test`）が検出する。ビルド構成を変えたらテスト内の `BUILDS` 表も直す。
- **Ctrl+C は Ruby の `Interrupt` 例外**（`runtime.c` の `prr_monitor_tick`）。ensure が走った後、または約 1 秒の猶予／2 回目の Ctrl+C で
  `prr_hw_release()` → `prr_reboot()`。ESP32 の `esp_restart()` は GPIO/LEDC をリセットしないため、
  **出力ピンを駆動するバインディングを足したら、3 ファイルそれぞれの `prr_hw_release()` で解放対象に含めること**
  （GPIO 出力は `track_output()`、PWM は `s_pwm` スロット）。`sleep` / `exit` は全ボード共通なので `runtime.c` にある。

#### C 層（`bindings.c`, `bindings_cyw43.c`, `esp32/main/bindings_esp32.c`）— picoruby を参照しつつ独自実装
- pico-sdk / ESP-IDF の API を mruby/c に直接バインドする独自コード。
- picoruby の C ポート（`ports/rp2040/cyw43.c` 等）は**設計参照・部分引用**してよい。
  コピーした箇所はコメントで出典ファイルパスを明記すること。
- ネットワーク層（`picoruby-socket`）の C ソースは**そのまま取り込む**。
  `picoruby_compat.h` で mruby/c ABI に橋渡しし、submodule update で追従できる状態を維持する。

#### Ruby 層（`hw_wrap.rb`, `cyw43_wrap.rb`）— **独自 API に振り切る**
- picoruby の Ruby クラス・メソッド名に縛られない。
  GPIO のビットフラグ方式など、picoruby の設計が冗長・複雑な箇所は prremote の API を優先する。

#### ボードライブラリ（`lib/prremote/boards/`）— ボード固有の便利クラスはランタイムに入れない
- 1 つのランタイムイメージを複数ボードが共有する（esp32 = M5GO / M5StickC PLUS）ため、
  ボード固有クラス（`M5StickCPlus`）やチップドライバ（`BM8563`）は **gem 同梱の Ruby ファイル**にし、
  ランタイムには組み込まない。共有イメージのシンボル表（`MAX_SYMBOLS_COUNT=500`、動的 256 使用済み@0.4.0）と
  ヒープ（96KB）を使わないボードにまで払わせないため。更新も gem だけで済む。
- ボード名は `install -b <board>` が `BORD` コマンドでランタイムに記録（ESP-IDF は NVS）し、
  READY 行の `board=` で返る。CLI はスクリプトが参照する定数に応じてライブラリを前置して
  **接続前に**コンパイルし（READY〜送信の間を空けない。ESP32 はポートを開くとリセットされうる）、
  READY の `board=` で対象ボードかを検査する（`Prremote::Boards`）。
- 新ボードを足すときは `Boards::FIRMWARE`（共有イメージの対応）と `Boards::LIBRARIES` に登録し、
  ファイル冒頭に使い方コメント・サンプルを同時にコミットする。

#### サンプル・ドキュメント方針
- 独自 API を採用した以上、`examples/` のサンプルと将来の README / docs が
  picoruby に代わる唯一の参照になる。
- 新しいペリフェラル対応を追加したら**必ずサンプル `.rb` も同時にコミット**する。
- サンプルは「コピペで動く」を原則とし、コメントで配線情報まで記載する（既存サンプル踏襲）。
