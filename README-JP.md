# OpenSUSI-EDA-Container (`v0.4.0`)

> Language: [English (README.md)](README.md) | **日本語**

**OpenSUSI × Google AI 支援チップ設計プラットフォーム**向けの、PDK 非依存・MPW シャトル非依存な標準オープンソース **EDA + AI 実行コンテナ**です。

- **公開イメージ (GHCR)**: `ghcr.io/opensusi/opensusi-eda:v0.4.0` (`linux/amd64`)
- **ツール／イメージバージョン定義 (Single Source of Truth)**: [`versions.env`](versions.env)

---

## コンテナの責務範囲と設計境界

| 本コンテナに含まれるもの | 意図的に含めないもの（実行時に外部供給） |
| :--- | :--- |
| **OpenROAD** (+ OpenSTA) — フロアプラン、配置配線 (P&R)、静的タイミング解析 (STA) | ファウンドリ PDK（`TR-1um`、`NEW-130E` など） |
| **Yosys** (+ `yosys-abc`) — RTL 論理合成 | MPW シャトル用 TEG / FILL / ロゴアセット |
| **KLayout (`0.30.13`)** — ヘッドレス DRC / LVS / MDP / 8×8 シャトル統合 | 設計者の RTL、SDC 制約、プロジェクトのシークレット |
| **Icarus Verilog (`iverilog` / `vvp`)** — RTL・ゲートレベルシミュレーション | |
| **ngspice** — トランジスタレベル・ポストレイアウト SPICE シミュレーション | |
| **Google Antigravity CLI (`agy`)** — ヘッドレス自律チップ設計エージェント | |
| **`gemini-api` CLI (`v0.5.0`)** — Self-Hosted Antigravity Environment ランタイム | |
| **Python 3** (+ PyYAML), `ripgrep`, `jq`, **Google Cloud CLI (`gcloud`)** | |
| *(オプション)* **Node.js 22 LTS + `@google/gemini-cli`** (`INSTALL_GEMINI_CLI=true`) | |

---

## 実行モード (`FLOW_MODE`)

`entrypoint.sh` は以下の 3 通りの起動方式に対応しています。

1. **直接コマンド実行**: `FLOW_MODE` および `GCS_INPUT_URI` が未設定の場合、引数に渡した任意のコマンドをそのまま実行します。
2. **構造化ローカル／CI 実行 (`FLOW_MODE`)**: 下表の `FLOW_MODE` を指定して定型フローを実行します。
3. **GCP Cloud Batch GCS ステージング実行**: `GCS_INPUT_URI` と `GCS_OUTPUT_URI`（必要に応じて `GCS_PDK_URI` / `SUBMISSION_GCS_URI`）を指定すると、GCS からリポジトリ／PDK スナップショットを取得して `FLOW_MODE` を実行し、検証済み成果物をアップロードします。詳細は [`gcp/README.md`](gcp/README.md) を参照してください。

| モード | 用途 | ローカル Docker 実行例 |
| :--- | :--- | :--- |
| **`signoff`** | 非 AI・決定論的 10-gate RTL-to-GDS + サインオフ検証 | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=signoff -e PROJECT_DIR=designs/poc_alu4 ghcr.io/opensusi/opensusi-eda:v0.4.0` |
| **`signoff-bundle`** | Pattern B クリーンルーム GDS サインオフ（テンプレートで事前ビルド済みの `<top_cell>_mpw_bundle.tar.gz` を検証） | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=signoff-bundle -e PROJECT_DIR=designs/my_chip ghcr.io/opensusi/opensusi-eda:v0.4.0` |
| **`shuttle-assemble`** | 公式 8×8 KLayout シャトルレチクル統合（`ALL_GDSII_MDP.gds`、`USERS.svg`、`USERS.md` を生成） | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=shuttle-assemble ghcr.io/opensusi/opensusi-eda:v0.4.0` |
| **`agy-cli`** | ヘッドレス Google Antigravity CLI (`agy`) による自律チップ設計ループ + 最終サインオフ検証 | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=agy-cli -e PROJECT_DIR=designs/my_chip -e GEMINI_API_KEY="$GEMINI_API_KEY" ghcr.io/opensusi/opensusi-eda:v0.4.0` |
| **`agy-design`** | Self-Hosted Antigravity エージェント実行ループ（`run_antigravity_agent.py` + `gemini-api`）+ 最終サインオフ検証 | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=agy-design -e PROJECT_DIR=designs/my_chip -e GEMINI_API_KEY="$GEMINI_API_KEY" ghcr.io/opensusi/opensusi-eda:v0.4.0` |
| **`agy-worker`** | Self-Hosted Antigravity ワーカーの接続（`gemini-api environments connect`） | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=agy-worker -e GEMINI_ENVIRONMENT_KEY="$GEMINI_ENVIRONMENT_KEY" ghcr.io/opensusi/opensusi-eda:v0.4.0` |
| **`ai-design`** | 従来のヘッドレス `@google/gemini-cli` 実行ループ（`INSTALL_GEMINI_CLI=true` でビルドしたイメージが必要） | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=ai-design -e PROJECT_DIR=designs/my_chip -e GOOGLE_GENAI_USE_VERTEXAI=true -e GOOGLE_CLOUD_PROJECT=<proj> opensusi-eda:v0.4.0` |

---

## クイックスタート

### 1. 公開イメージの取得とツールバージョン確認

```bash
docker pull --platform linux/amd64 ghcr.io/opensusi/opensusi-eda:v0.4.0

# コンテナに組み込まれた EDA / AI CLI のバージョンを確認
docker run --rm --platform linux/amd64 ghcr.io/opensusi/opensusi-eda:v0.4.0 \
  cat /etc/opensusi-eda-versions.json
```

### 2. ローカル Docker ビルドとスモークテスト

```bash
source versions.env
docker build --platform "${TARGET_PLATFORM}" \
  --build-arg BASE_IMAGE="${BASE_IMAGE}" \
  --build-arg IMAGE_VERSION="${IMAGE_VERSION}" \
  --build-arg KLAYOUT_VERSION="${KLAYOUT_VERSION}" \
  --build-arg NODE_MAJOR="${NODE_MAJOR}" \
  --build-arg INSTALL_GEMINI_CLI="${INSTALL_GEMINI_CLI}" \
  --build-arg GEMINI_CLI_VERSION="${GEMINI_CLI_VERSION}" \
  --build-arg INSTALL_GEMINI_API_CLI="${INSTALL_GEMINI_API_CLI}" \
  --build-arg GEMINI_API_CLI_VERSION="${GEMINI_API_CLI_VERSION}" \
  --build-arg INSTALL_AGY_CLI="${INSTALL_AGY_CLI}" \
  --build-arg INSTALL_GCLOUD="${INSTALL_GCLOUD}" \
  -t "opensusi-eda:${IMAGE_VERSION}" .

# バージョン確認と組み込みスモークテストの実行
docker run --rm --platform "${TARGET_PLATFORM}" "opensusi-eda:${IMAGE_VERSION}" \
  bash -c "cat /etc/opensusi-eda-versions.json && /opt/opensusi/scripts/smoke_test.sh"
```

---

## リポジトリ構成

```text
OpenSUSI-EDA-Container/
├── README.md                    # 英語版ドキュメント
├── README-JP.md                 # 日本語版ドキュメント（本ファイル）
├── Dockerfile                   # マルチステージ EDA + AI コンテナ定義
├── versions.env                 # 固定ツール・イメージバージョン定義 (Single Source of Truth)
├── entrypoint.sh                # ローカル Docker / CI / GCP Cloud Batch 統合エントリポイント
├── scripts/
│   ├── dump_versions.sh         # ビルド時に /etc/opensusi-eda-versions.json を出力
│   └── smoke_test.sh            # 組み込み EDA & AI CLI 動作確認テスト
├── gcp/                         # GCP Cloud Batch 初期化・ジョブ投入スクリプト群
│   ├── README.md                # GCP デプロイガイド
│   ├── batch-job.json.tpl       # Cloud Batch ジョブ定義テンプレート
│   ├── setup_gcp_aggregation.sh # GCP プロジェクト初期構築スクリプト
│   └── submit_batch.sh          # Cloud Batch 手動ジョブ投入スクリプト
└── .github/workflows/
    └── build-release.yml        # 自動ビルド・スモークテスト・GHCR / AR 公開ワークフロー
```

---

## ライセンス

[Apache License 2.0](LICENSE) の下で公開されています。
