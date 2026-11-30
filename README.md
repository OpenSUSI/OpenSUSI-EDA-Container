# OpenSUSI-EDA-Container (`v0.2.0`)

Standardized, PDK-agnostic, MPW-shuttle-agnostic open-source **EDA + Remote Gemini AI** execution container for the **OpenSUSI × Google Aggregation-Site Chip Design Platform**.

---

## Scope & Design Boundary

| Included in This Container | Deliberately Excluded (Supplied at Runtime) |
| :--- | :--- |
| **OpenROAD** (+ OpenSTA) — Floorplan, P&R, STA | Foundry PDKs (`TR-1um`, `NEW-130E`, etc.) |
| **Yosys** (+ `yosys-abc`) — RTL synthesis | MPW shuttle TEG / FILL / logo assets |
| **KLayout (`0.30.13`)** — Headless DRC / LVS / MDP / 8×8 Shuttle Assembly | Designer RTL, SDC, and project secrets |
| **Icarus Verilog (`iverilog` / `vvp`)** — RTL & Gate-level simulation | |
| **ngspice** — Transistor-level & post-layout SPICE simulation | |
| **Node.js 22 LTS + `@google/gemini-cli`** — Headless Vertex AI chip design agent | |
| **Python 3** (+ PyYAML) & **Google Cloud CLI (`gcloud`)** | |

---

## Execution Modes (`FLOW_MODE`)

| Mode | Purpose | Local Docker Example (`TR-1um_MPW_2027TEST`) |
| :--- | :--- | :--- |
| **`signoff`** | Non-AI deterministic 10-gate RTL-to-GDS + Sign-Off | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=signoff -e PROJECT_DIR=designs/poc_alu4 opensusi-eda:v0.2.0` |
| **`shuttle-assemble`** | Official 8×8 KLayout shuttle assembly (`ALL_GDSII_MDP.gds`, `USERS.svg`, `USERS.md`) | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=shuttle-assemble opensusi-eda:v0.2.0` |
| **`ai-design`** | Headless Gemini CLI (Vertex AI / API key) autonomous chip design loop | `docker run --rm --platform linux/amd64 -v "$PWD:/work" -e FLOW_MODE=ai-design -e PROJECT_DIR=designs/my_chip -e GOOGLE_GENAI_USE_VERTEXAI=true -e GOOGLE_CLOUD_PROJECT=<proj> opensusi-eda:v0.2.0` |

---

## Quick Start (Local Docker Build & Verification)

```bash
source versions.env
docker build --platform linux/amd64 \
  --build-arg BASE_IMAGE="${BASE_IMAGE}" \
  --build-arg IMAGE_VERSION="${IMAGE_VERSION}" \
  --build-arg KLAYOUT_VERSION="${KLAYOUT_VERSION}" \
  --build-arg NODE_MAJOR="${NODE_MAJOR}" \
  --build-arg INSTALL_GEMINI_CLI="${INSTALL_GEMINI_CLI}" \
  --build-arg GEMINI_CLI_VERSION="${GEMINI_CLI_VERSION}" \
  --build-arg INSTALL_GCLOUD="${INSTALL_GCLOUD}" \
  -t "opensusi-eda:${IMAGE_VERSION}" .

# Inspect baked-in EDA & Gemini CLI versions
docker run --rm --platform linux/amd64 "opensusi-eda:${IMAGE_VERSION}" cat /etc/opensusi-eda-versions.json
```
