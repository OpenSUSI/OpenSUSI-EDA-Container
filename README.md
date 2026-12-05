# OpenSUSI-EDA-Container (`v0.4.0`)

> Language: **English** | [日本語 (README-JP.md)](README-JP.md)

Standardized, PDK-agnostic, MPW-shuttle-agnostic open-source **EDA + AI Execution Container** for the **OpenSUSI × Google AI-Assisted Chip Design Platform**.

- **Published Image (GHCR)**: `ghcr.io/opensusi/opensusi-eda:v0.4.0` (`linux/amd64`)
- **Single Source of Truth for Pinned Versions**: [`versions.env`](versions.env)

---

## Scope & Design Boundary

| Included in This Container | Deliberately Excluded (Supplied at Runtime) |
| :--- | :--- |
| **OpenROAD** (+ OpenSTA) — Floorplan, P&R, STA | Foundry PDKs (`TR-1um`, `NEW-130E`, etc.) |
| **Yosys** (+ `yosys-abc`) — RTL synthesis | MPW shuttle TEG / FILL / logo assets |
| **KLayout (`0.30.13`)** — Headless DRC / LVS / MDP / 8×8 Shuttle Assembly | Designer RTL, SDC, and project secrets |
| **Icarus Verilog (`iverilog` / `vvp`)** — RTL & Gate-level simulation | |
| **ngspice** — Transistor-level & post-layout SPICE simulation | |
| **Google Antigravity CLI (`agy`)** — Headless autonomous chip design agent | |
| **`gemini-api` CLI (`v0.5.0`)** — Self-Hosted Antigravity Environment runtime | |
| **Python 3** (+ PyYAML), `ripgrep`, `jq`, & **Google Cloud CLI (`gcloud`)** | |
| *(Optional)* **Node.js 22 LTS + `@google/gemini-cli`** (`INSTALL_GEMINI_CLI=true`) | |

---

## Execution Modes (`FLOW_MODE`)

`entrypoint.sh` supports three invocation patterns:

1. **Direct Command**: Pass any command directly when `FLOW_MODE` and `GCS_INPUT_URI` are unset.
2. **Structured Local / CI `FLOW_MODE`**: Set `FLOW_MODE` as listed below.
3. **GCP Cloud Batch GCS Staging**: Set `GCS_INPUT_URI` and `GCS_OUTPUT_URI` (plus optional `GCS_PDK_URI` / `SUBMISSION_GCS_URI`) to fetch repo/PDK snapshots from GCS, run `FLOW_MODE`, and upload sanitized outputs. See [`gcp/README.md`](gcp/README.md).

| Mode | Purpose | Local Docker Example |
| :--- | :--- | :--- |
| **`signoff`** | Non-AI deterministic 10-gate RTL-to-GDS + Sign-Off | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=signoff -e PROJECT_DIR=designs/poc_alu4 ghcr.io/opensusi/opensusi-eda:v0.4.0` |
| **`signoff-bundle`** | Pattern B Clean-Room GDS-level Sign-Off for pre-built template bundles (`<top_cell>_mpw_bundle.tar.gz`) | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=signoff-bundle -e PROJECT_DIR=designs/my_chip ghcr.io/opensusi/opensusi-eda:v0.4.0` |
| **`shuttle-assemble`** | Official 8×8 KLayout shuttle assembly (`ALL_GDSII_MDP.gds`, `USERS.svg`, `USERS.md`) | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=shuttle-assemble ghcr.io/opensusi/opensusi-eda:v0.4.0` |
| **`agy-cli`** | Headless Google Antigravity CLI (`agy`) autonomous chip design loop + final deterministic sign-off | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=agy-cli -e PROJECT_DIR=designs/my_chip -e GEMINI_API_KEY="$GEMINI_API_KEY" ghcr.io/opensusi/opensusi-eda:v0.4.0` |
| **`agy-design`** | Self-hosted Antigravity agent loop (`run_antigravity_agent.py` + `gemini-api`) + final sign-off | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=agy-design -e PROJECT_DIR=designs/my_chip -e GEMINI_API_KEY="$GEMINI_API_KEY" ghcr.io/opensusi/opensusi-eda:v0.4.0` |
| **`agy-worker`** | Connect a self-hosted Antigravity worker (`gemini-api environments connect`) | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=agy-worker -e GEMINI_ENVIRONMENT_KEY="$GEMINI_ENVIRONMENT_KEY" ghcr.io/opensusi/opensusi-eda:v0.4.0` |
| **`ai-design`** | Legacy headless `@google/gemini-cli` loop (requires image built with `INSTALL_GEMINI_CLI=true`) | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=ai-design -e PROJECT_DIR=designs/my_chip -e GOOGLE_GENAI_USE_VERTEXAI=true -e GOOGLE_CLOUD_PROJECT=<proj> opensusi-eda:v0.4.0` |

---

## Quick Start

### 1. Pull Pre-Built Image & Inspect Tool Versions

```bash
docker pull --platform linux/amd64 ghcr.io/opensusi/opensusi-eda:v0.4.0

# Inspect baked-in EDA & AI CLI versions
docker run --rm --platform linux/amd64 ghcr.io/opensusi/opensusi-eda:v0.4.0 \
  cat /etc/opensusi-eda-versions.json
```

### 2. Local Docker Build & Smoke Test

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

# Inspect baked-in versions and run built-in smoke test
docker run --rm --platform "${TARGET_PLATFORM}" "opensusi-eda:${IMAGE_VERSION}" \
  bash -c "cat /etc/opensusi-eda-versions.json && /opt/opensusi/scripts/smoke_test.sh"
```

---

## Repository Structure

```text
OpenSUSI-EDA-Container/
├── README.md                    # English documentation
├── README-JP.md                 # Japanese documentation (日本語版)
├── Dockerfile                   # Multi-stage EDA + AI container definition
├── versions.env                 # Pinned tool & image versions (Single Source of Truth)
├── entrypoint.sh                # Unified Local Docker / CI / GCP Cloud Batch entrypoint
├── scripts/
│   ├── dump_versions.sh         # Emits /etc/opensusi-eda-versions.json at build time
│   └── smoke_test.sh            # Built-in EDA & AI CLI verification suite
├── gcp/                         # GCP Cloud Batch bootstrap & submission helpers
│   ├── README.md                # GCP deployment guide
│   ├── batch-job.json.tpl       # Cloud Batch job specification template
│   ├── setup_gcp_aggregation.sh # One-shot GCP project bootstrap script
│   └── submit_batch.sh          # Manual Cloud Batch job submitter
└── .github/workflows/
    └── build-release.yml        # Automated build, smoke test, and GHCR / AR publishing
```

---

## License

Licensed under the [Apache License 2.0](LICENSE).
