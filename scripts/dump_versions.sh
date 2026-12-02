#!/usr/bin/env bash
# ==============================================================================
# Emit pinned EDA & AI tool versions as JSON (saved to /etc/opensusi-eda-versions.json)
# ==============================================================================
set -euo pipefail

python3 - <<'PY'
import json, os, shutil, subprocess

def run(cmd):
    try:
        p = subprocess.run(cmd, shell=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=15)
        for line in p.stdout.splitlines():
            s = line.strip()
            if s:
                return s
        return "unknown"
    except Exception as e:
        return f"error: {e}"

data = {
    "container_version": os.environ.get("OPENSUSI_EDA_CONTAINER_VERSION", "dev"),
    "tools": {
        "openroad": run("openroad -version"),
        "yosys": run("yosys -V"),
        "klayout": run("klayout -v"),
        "iverilog": run("iverilog -V"),
        "ngspice": run("ngspice -v | grep -i ngspice | head -n 1"),
        "python3": run("python3 --version"),
        "node": run("node --version") if shutil.which("node") else "not-installed",
        "gemini_cli": run("gemini --version") if shutil.which("gemini") else "not-installed",
        "gemini_api_cli": run("gemini-api --version") if shutil.which("gemini-api") else "not-installed",
        "agy_cli": run("agy --version") if shutil.which("agy") else "not-installed",
        "gcloud": run("gcloud --version | head -n 1") if shutil.which("gcloud") else "not-installed",
    },
}
print(json.dumps(data, indent=2))
PY
