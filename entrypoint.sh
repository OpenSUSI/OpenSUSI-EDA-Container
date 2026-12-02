#!/usr/bin/env bash
# ==============================================================================
# OpenSUSI EDA + AI Container Entrypoint (v0.2.0)
#
# Execution Modes (controlled by FLOW_MODE and GCS_INPUT_URI):
#
#   A. Direct / Interactive Command (GCS_INPUT_URI unset & FLOW_MODE unset):
#      docker run --rm -v "$PWD:/work" opensusi-eda:v0.2.0 <command...>
#
#   B. Structured FLOW_MODE (works in BOTH Local Docker and GCP Cloud Batch):
#      1) FLOW_MODE=signoff
#         Deterministic non-AI EDA & 10-gate Sign-Off.
#         - Aggregation Site (PROJECT_DIR set): bash platform/flow/run_all.sh --project "${PROJECT_DIR}"
#         - Legacy Template (PROJECT_DIR unset): ${FLOW_CMD:-bash flow/run_all.sh}
#
#      2) FLOW_MODE=ai-design
#         Headless Gemini CLI (Vertex AI IAM or GEMINI_API_KEY) + EDA loop inside container.
#         - Requires PROJECT_DIR (e.g. designs/my_chip)
#         - Reads .gemini/GEMINI.md, tools/versions.yaml, .gemini/skills/*/SKILL.md
#         - Iterates until platform/flow/run_all.sh --project "${PROJECT_DIR}" passes all 10 gates
#         - Captures structured telemetry in output/<id>/reports/ai_usage.json
#
#      3) FLOW_MODE=shuttle-assemble
#         Official KLayout MPW shuttle reticle assembly (8x8 ALL_GDSII_MDP.gds + USERS.svg/USERS.md).
#         - Runs klayout -b -r platform/scripts/assemble_shuttle.py
#
#   C. GCP Cloud Batch GCS Staging (when GCS_INPUT_URI and GCS_OUTPUT_URI are set):
#      - Downloads repo snapshot from GCS_INPUT_URI to /work/job
#      - Optionally mounts NDA PDK overlay from GCS_PDK_URI (read-only staging)
#      - Executes selected FLOW_MODE (default: signoff)
#      - Uploads sanitized outputs to GCS_OUTPUT_URI (and verified GDS to SUBMISSION_GCS_URI)
# ==============================================================================
set -euo pipefail

export QT_QPA_PLATFORM="${QT_QPA_PLATFORM:-offscreen}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
export GEMINI_TELEMETRY_ENABLED="${GEMINI_TELEMETRY_ENABLED:-false}"
export GEMINI_CLI_TRUST_WORKSPACE="${GEMINI_CLI_TRUST_WORKSPACE:-true}"

run_flow_mode() {
    local mode="$1"
    case "${mode}" in
        signoff)
            if [[ -n "${PROJECT_DIR:-}" && -f "platform/flow/run_all.sh" ]]; then
                echo "=== [FLOW_MODE=signoff] Deterministic Aggregation Site Sign-Off (${PROJECT_DIR}) ==="
                bash platform/flow/run_all.sh --project "${PROJECT_DIR}"
            else
                local cmd="${FLOW_CMD:-bash flow/run_all.sh}"
                echo "=== [FLOW_MODE=signoff] Running: ${cmd} ==="
                bash -lc "${cmd}"
            fi
            ;;

        ai-design)
            if [[ -z "${PROJECT_DIR:-}" ]]; then
                echo "ERROR: FLOW_MODE=ai-design requires PROJECT_DIR (e.g. designs/my_chip)." >&2
                return 2
            fi
            if ! command -v gemini >/dev/null 2>&1; then
                echo "ERROR: 'gemini' CLI not found in container image." >&2
                return 2
            fi
            if [[ "${GOOGLE_GENAI_USE_VERTEXAI:-false}" != "true" && -z "${GEMINI_API_KEY:-}" ]]; then
                echo "ERROR: Configure Vertex AI (GOOGLE_GENAI_USE_VERTEXAI=true + GOOGLE_CLOUD_PROJECT) or GEMINI_API_KEY." >&2
                return 2
            fi

            local project_id
            project_id="$(basename "${PROJECT_DIR}")"
            mkdir -p "output/${project_id}/logs" "output/${project_id}/reports"

            local model="${GEMINI_MODEL:-gemini-2.5-pro}"
            local instruction="${GEMINI_INSTRUCTION:-Implement the chip design from ${PROJECT_DIR}/docs/design-spec.md and achieve PASS across all 10 sign-off gates.}"

            local prompt
            prompt=$(cat <<EOF
You are operating inside the OpenSUSI Aggregation Site container in headless autonomous mode.
Target project directory: ${PROJECT_DIR}

Mandatory rules:
1. Read .gemini/GEMINI.md, tools/versions.yaml, and all relevant skills under .gemini/skills/*/SKILL.md before writing code.
2. Read ${PROJECT_DIR}/docs/design-spec.md and ${PROJECT_DIR}/design.yaml.
3. ONLY create or edit files inside ${PROJECT_DIR}/. NEVER edit .github/, tools/, .gemini/, platform/, shuttle/, or other designs/.
4. Run 'bash platform/flow/run_all.sh --project ${PROJECT_DIR}' and iterate on RTL, constraints, or testbench until ${PROJECT_DIR}/reports/summary.json reports "overall_status": "PASS" across all 10 gates (rtl_sim, synth, gl_sim, floorplan, route, precheck, drc, lvs, mdp_ip62, sta).
5. Never waive or bypass DRC, LVS, Precheck, or testbench failures.

User instruction:
${instruction}
EOF
)
            echo "=== [FLOW_MODE=ai-design] Launching Headless Gemini CLI ==="
            echo "  Project  : ${PROJECT_DIR}"
            echo "  Model    : ${model}"
            echo "  VertexAI : ${GOOGLE_GENAI_USE_VERTEXAI:-false} (project=${GOOGLE_CLOUD_PROJECT:-unset}, location=${GOOGLE_CLOUD_LOCATION:-global})"

            local ai_rc=0
            gemini --model "${model}" \
                   --yolo \
                   --skip-trust \
                   --output-format json \
                   -p "${prompt}" \
                   > "output/${project_id}/reports/ai_usage.json" \
                   2> "output/${project_id}/logs/gemini_agent.log" || ai_rc=$?

            echo "  Gemini CLI exited with code ${ai_rc}."
            if [[ "${ai_rc}" -ne 0 ]]; then
                echo "=== Gemini CLI stderr (tail) ==="
                tail -n 60 "output/${project_id}/logs/gemini_agent.log" || true
                echo "=== Gemini CLI stdout (tail) ==="
                tail -n 40 "output/${project_id}/reports/ai_usage.json" || true
            fi
            # Verify final deterministic sign-off state
            if [[ -f "platform/flow/run_all.sh" ]]; then
                echo "=== [FLOW_MODE=ai-design] Running Final Sign-Off Verification ==="
                local flow_rc=0
                bash platform/flow/run_all.sh --project "${PROJECT_DIR}" || flow_rc=$?
                return "${flow_rc}"
            else
                return "${ai_rc}"
            fi
            ;;

        agy-worker)
            if ! command -v gemini-api >/dev/null 2>&1; then
                echo "ERROR: 'gemini-api' CLI not found in container image." >&2
                return 2
            fi
            if [[ -z "${GEMINI_ENVIRONMENT_KEY:-}" ]]; then
                echo "ERROR: FLOW_MODE=agy-worker requires GEMINI_ENVIRONMENT_KEY." >&2
                return 2
            fi
            local root_dir="${AGY_ROOT_DIR:-${PWD}}"
            local work_dir="${AGY_WORKDIR:-${root_dir}}"
            local cmd_timeout="${AGY_COMMAND_TIMEOUT:-10m}"
            echo "=== [FLOW_MODE=agy-worker] Connecting Self-Hosted Antigravity Environment ==="
            echo "  Root Dir        : ${root_dir}"
            echo "  Work Dir        : ${work_dir}"
            echo "  Command Timeout : ${cmd_timeout}"
            exec gemini-api environments connect \
                --environment-key "${GEMINI_ENVIRONMENT_KEY}" \
                --root-dir "${root_dir}" \
                --workdir "${work_dir}" \
                --command-timeout "${cmd_timeout}"
            ;;

        agy-cli)
            if [[ -z "${PROJECT_DIR:-}" ]]; then
                echo "ERROR: FLOW_MODE=agy-cli requires PROJECT_DIR (e.g. designs/my_chip)." >&2
                return 2
            fi
            if ! command -v agy >/dev/null 2>&1; then
                echo "ERROR: 'agy' CLI not found in container image." >&2
                return 2
            fi
            local project_id
            project_id="$(basename "${PROJECT_DIR}")"
            mkdir -p "output/${project_id}/logs" "output/${project_id}/reports"

            local instruction="${AGY_INSTRUCTION:-Implement the chip design from ${PROJECT_DIR}/docs/design-spec.md and achieve PASS across all 10 sign-off gates.}"
            local print_timeout="${AGY_PRINT_TIMEOUT:-20m}"
            local agy_args=(
                --dangerously-skip-permissions
                --output-format stream-json
                --print-timeout "${print_timeout}"
            )
            if [[ -n "${AGY_MODEL:-}" ]]; then
                agy_args+=(--model "${AGY_MODEL}")
            fi
            if [[ -n "${GEMINI_API_KEY:-}" ]]; then
                agy_args+=(--settings '{"modelProvider":"gemini"}')
            fi
            if [[ "${AGY_SANDBOX:-false}" == "true" ]]; then
                agy_args+=(--sandbox)
            fi
            local prompt
            prompt=$(cat <<EOF
You are operating inside the OpenSUSI Aggregation Site workspace via Antigravity CLI headless mode.
Target project directory: ${PROJECT_DIR}

Mandatory rules:
1. Read AGENTS.md, tools/versions.yaml, and all relevant skills under .agents/skills/*/SKILL.md before writing code.
2. Read ${PROJECT_DIR}/docs/design-spec.md and ${PROJECT_DIR}/design.yaml.
3. ONLY create or edit files inside ${PROJECT_DIR}/. NEVER edit .github/, tools/, .agents/, .gemini/, platform/, shuttle/, or other designs/.
4. Run 'bash platform/flow/run_all.sh --project ${PROJECT_DIR}' and iterate on RTL, constraints, or testbench until ${PROJECT_DIR}/reports/summary.json reports "overall_status": "PASS" across all 10 gates.
5. Never waive or bypass DRC, LVS, Precheck, IP62, or testbench failures.

User instruction:
${instruction}
EOF
)
            echo "=== [FLOW_MODE=agy-cli] Running Antigravity CLI Headless ==="
            echo "  Project       : ${PROJECT_DIR}"
            echo "  Model         : ${AGY_MODEL:-<default>}"
            echo "  Print Timeout : ${print_timeout}"
            local agy_rc=0
            agy -p "${prompt}" "${agy_args[@]}" \
                2>&1 | tee "output/${project_id}/logs/agy_cli.jsonl" || agy_rc=$?
            echo "  agy CLI exited with code ${agy_rc}."
            if [[ -f "platform/flow/run_all.sh" ]]; then
                echo "=== [FLOW_MODE=agy-cli] Running Final Sign-Off Verification ==="
                local flow_rc=0
                bash platform/flow/run_all.sh --project "${PROJECT_DIR}" || flow_rc=$?
                return "${flow_rc}"
            fi
            return "${agy_rc}"
            ;;

        agy-design)
            if [[ -z "${PROJECT_DIR:-}" ]]; then
                echo "ERROR: FLOW_MODE=agy-design requires PROJECT_DIR (e.g. designs/my_chip)." >&2
                return 2
            fi
            if ! command -v gemini-api >/dev/null 2>&1; then
                echo "ERROR: 'gemini-api' CLI not found in container image." >&2
                return 2
            fi
            if [[ -z "${GEMINI_API_KEY:-}" ]]; then
                echo "ERROR: FLOW_MODE=agy-design requires GEMINI_API_KEY." >&2
                return 2
            fi
            if [[ ! -f "platform/scripts/run_antigravity_agent.py" ]]; then
                echo "ERROR: platform/scripts/run_antigravity_agent.py not found in workspace." >&2
                return 2
            fi
            echo "=== [FLOW_MODE=agy-design] Launching Antigravity Agent (Self-Hosted Mode) ==="
            local agy_rc=0
            python3 platform/scripts/run_antigravity_agent.py \
                --project "${PROJECT_DIR}" \
                --local-worker || agy_rc=$?
            if [[ -f "platform/flow/run_all.sh" ]]; then
                echo "=== [FLOW_MODE=agy-design] Running Final Sign-Off Verification ==="
                local flow_rc=0
                bash platform/flow/run_all.sh --project "${PROJECT_DIR}" || flow_rc=$?
                return "${flow_rc}"
            fi
            return "${agy_rc}"
            ;;

        shuttle-assemble)
            echo "=== [FLOW_MODE=shuttle-assemble] Running KLayout MPW Shuttle Assembly ==="
            if [[ ! -f "platform/scripts/assemble_shuttle.py" ]]; then
                echo "ERROR: platform/scripts/assemble_shuttle.py not found in workspace." >&2
                return 2
            fi
            # Ensure every merged project's verified IP62 MDP GDS is present (fetch from GCS or rebuild)
            python3 - <<'PY'
import json, subprocess, sys
from pathlib import Path
sys.path.insert(0, "platform/scripts")
from config_loader import load_design_and_pdk, load_yaml

root = Path(".")
alloc = load_yaml(root / "shuttle/allocation.yaml")
for slot in alloc.get("slots", []):
    pid = (slot.get("project_id") or "").strip()
    if not pid or slot.get("status") != "merged":
        continue
    design, _, pdir = load_design_and_pdk(f"designs/{pid}", root)
    mdp_file = design.get("signoff", {}).get("mdp", {}).get("file", f"IP62_{pid}.gds")
    local_mdp = root / "output" / pid / "gds" / mdp_file
    if local_mdp.is_file():
        continue
    sub_p = pdir / "submission.json"
    fetched = False
    if sub_p.is_file():
        gcs_uri = (json.loads(sub_p.read_text()).get("gcs_uri") or "").rstrip("/")
        if gcs_uri.startswith("gs://") and not gcs_uri.endswith("/local"):
            local_mdp.parent.mkdir(parents=True, exist_ok=True)
            rc = subprocess.run(["gcloud", "storage", "cp", f"{gcs_uri}/gds/{mdp_file}", str(local_mdp)]).returncode
            fetched = (rc == 0 and local_mdp.is_file())
    if not fetched:
        print(f"Rebuilding merged project designs/{pid} for shuttle assembly...")
        subprocess.check_call(["bash", "platform/flow/run_all.sh", "--project", f"designs/{pid}"])
PY
            klayout -b -r platform/scripts/assemble_shuttle.py
            ;;

        *)
            echo "ERROR: Unsupported FLOW_MODE '${mode}'. Expected: signoff | ai-design | agy-cli | agy-design | agy-worker | shuttle-assemble." >&2
            return 2
            ;;
    esac
}

# ------------------------------------------------------------------------------
# Mode A / B (Local Docker execution when GCS_INPUT_URI is unset)
# ------------------------------------------------------------------------------
if [[ -z "${GCS_INPUT_URI:-}" ]]; then
    if [[ -n "${FLOW_MODE:-}" && "$#" -eq 0 ]]; then
        run_flow_mode "${FLOW_MODE}"
        exit $?
    elif [[ "$#" -eq 0 ]]; then
        if [[ -n "${PROJECT_DIR:-}" && -f "platform/flow/run_all.sh" ]]; then
            exec bash platform/flow/run_all.sh --project "${PROJECT_DIR}"
        elif [[ -f "flow/run_all.sh" ]]; then
            exec bash flow/run_all.sh
        else
            echo "OpenSUSI EDA + AI Container (${OPENSUSI_EDA_CONTAINER_VERSION:-dev}). Set FLOW_MODE=signoff|ai-design|shuttle-assemble or pass a command."
            exit 0
        fi
    else
        exec "$@"
    fi
fi

# ------------------------------------------------------------------------------
# Mode C: GCP Cloud Batch Execution Mode (GCS_INPUT_URI set)
# ------------------------------------------------------------------------------
if [[ -z "${GCS_OUTPUT_URI:-}" ]]; then
    echo "ERROR: GCS_OUTPUT_URI must be set when GCS_INPUT_URI is specified." >&2
    exit 2
fi

EFFECTIVE_MODE="${FLOW_MODE:-signoff}"
WORK_ROOT="${OPENSUSI_WORK_ROOT:-/work/job}"
mkdir -p "${WORK_ROOT}"
cd "${WORK_ROOT}"

echo "========================================================================"
echo " OpenSUSI EDA + AI Container — GCP Cloud Batch Execution"
echo "   Container Version : ${OPENSUSI_EDA_CONTAINER_VERSION:-unknown}"
echo "   Flow Mode         : ${EFFECTIVE_MODE}"
echo "   Project Dir       : ${PROJECT_DIR:-<legacy root>}"
echo "   Input URI         : ${GCS_INPUT_URI}"
echo "   PDK URI           : ${GCS_PDK_URI:-<embedded in repo>}"
echo "   Output URI        : ${GCS_OUTPUT_URI}"
echo "========================================================================"

if [[ -f /etc/opensusi-eda-versions.json ]]; then
    cat /etc/opensusi-eda-versions.json
fi

echo "=== [Batch 1/4] Fetching repository snapshot from GCS ==="
gcloud storage cp "${GCS_INPUT_URI}" /tmp/input_repo.tar.gz
tar -xzf /tmp/input_repo.tar.gz -C "${WORK_ROOT}"
rm -f /tmp/input_repo.tar.gz

if [[ -n "${GCS_PDK_URI:-}" ]]; then
    echo "=== [Batch 2/4] Fetching runtime PDK overlay from GCS ==="
    PDK_TARGET="${WORK_ROOT}/platform/pdk"
    [[ ! -d "${WORK_ROOT}/platform" ]] && PDK_TARGET="${WORK_ROOT}/pdk"
    mkdir -p "${PDK_TARGET}"
    if [[ "${GCS_PDK_URI}" == *.tar.gz || "${GCS_PDK_URI}" == *.tgz ]]; then
        gcloud storage cp "${GCS_PDK_URI}" /tmp/pdk_overlay.tar.gz
        tar -xzf /tmp/pdk_overlay.tar.gz -C "${PDK_TARGET}"
        rm -f /tmp/pdk_overlay.tar.gz
    else
        gcloud storage cp -r "${GCS_PDK_URI%/}/*" "${PDK_TARGET}/"
    fi
else
    echo "=== [Batch 2/4] Using PDK configured in repository ==="
fi

echo "=== [Batch 3/4] Executing FLOW_MODE=${EFFECTIVE_MODE} ==="
FLOW_RC=0
run_flow_mode "${EFFECTIVE_MODE}" || FLOW_RC=$?

echo "=== [Batch 4/4] Uploading sanitized outputs to ${GCS_OUTPUT_URI} (exit=${FLOW_RC}) ==="
if [[ ("${EFFECTIVE_MODE}" == "ai-design" || "${EFFECTIVE_MODE}" == "agy-design") && -n "${PROJECT_DIR:-}" && -d "${WORK_ROOT}/${PROJECT_DIR}" ]]; then
    # Upload sanitized designer workspace back for PR commit (never upload raw NDA PDK)
    gcloud storage cp -r "${WORK_ROOT}/${PROJECT_DIR}" "${GCS_OUTPUT_URI%/}/designs/" || true
fi

if [[ "${EFFECTIVE_MODE}" == "shuttle-assemble" ]]; then
    for rel in output/shuttle shuttle/manifest.json USERS.md USERS.svg; do
        if [[ -e "${WORK_ROOT}/${rel}" ]]; then
            gcloud storage cp -r "${WORK_ROOT}/${rel}" "${GCS_OUTPUT_URI%/}/${rel}" || true
        fi
    done
fi

if [[ -d "${WORK_ROOT}/output" ]]; then
    # Strip transient work/ directories unless UPLOAD_WORK=true
    if [[ "${UPLOAD_WORK:-false}" != "true" ]]; then
        find "${WORK_ROOT}/output" -type d -name work -exec rm -rf {} + 2>/dev/null || true
    fi
    gcloud storage cp -r "${WORK_ROOT}/output" "${GCS_OUTPUT_URI%/}/" || true
fi

# Promote immutable verified artifacts on clean-room signoff PASS
if [[ "${EFFECTIVE_MODE}" == "signoff" && "${FLOW_RC}" -eq 0 && -n "${SUBMISSION_GCS_URI:-}" && -n "${PROJECT_DIR:-}" ]]; then
    PROJECT_ID="$(basename "${PROJECT_DIR}")"
    echo "=== Promoting verified artifacts to ${SUBMISSION_GCS_URI} ==="
    if [[ -d "${WORK_ROOT}/output/${PROJECT_ID}/gds" ]]; then
        gcloud storage cp -r "${WORK_ROOT}/output/${PROJECT_ID}/gds/*" "${SUBMISSION_GCS_URI%/}/gds/" || true
    fi
    if [[ -d "${WORK_ROOT}/output/${PROJECT_ID}/package" ]]; then
        gcloud storage cp -r "${WORK_ROOT}/output/${PROJECT_ID}/package/*" "${SUBMISSION_GCS_URI%/}/package/" || true
    fi
fi

echo "Batch job finished with exit code ${FLOW_RC}."
exit "${FLOW_RC}"
