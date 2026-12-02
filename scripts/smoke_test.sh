#!/usr/bin/env bash
# ==============================================================================
# Smoke test for OpenSUSI-EDA-Container (v0.2.0)
# Verifies OpenROAD, Yosys, KLayout, iverilog/vvp, ngspice, Python3, Node, Gemini CLI
# ==============================================================================
set -euo pipefail

echo "=== Smoke Test: Checking EDA & AI Tool Binaries ==="
for tool in openroad yosys iverilog vvp klayout ngspice python3; do
    command -v "${tool}" >/dev/null 2>&1 || { echo "FAIL: missing ${tool}" >&2; exit 1; }
    echo "  OK: $(command -v "${tool}")"
done

if command -v gemini >/dev/null 2>&1; then
    echo "  OK: $(command -v node) ($(node --version))"
    echo "  OK: $(command -v gemini) ($(gemini --version))"
else
    echo "  WARN: gemini CLI not installed in this image variant"
fi

echo "=== Smoke Test: Version Metadata ==="
cat /etc/opensusi-eda-versions.json

echo "=== Smoke Test: Entrypoint Syntax ==="
bash -n /opt/opensusi/entrypoint.sh

TMPD="$(mktemp -d)"
trap 'rm -rf "${TMPD}"' EXIT

echo "=== Smoke Test: iverilog + vvp ==="
cat > "${TMPD}/t.v" <<'EOF'
module t; initial begin $display("IVERILOG_OK"); $finish; end endmodule
EOF
iverilog -o "${TMPD}/t.vvp" "${TMPD}/t.v"
vvp "${TMPD}/t.vvp" | grep -q "IVERILOG_OK"

echo "=== Smoke Test: yosys ==="
cat > "${TMPD}/s.v" <<'EOF'
module s(input a, input b, output y); assign y = a & b; endmodule
EOF
yosys -q -p "read_verilog ${TMPD}/s.v; synth -top s; stat"

echo "=== Smoke Test: openroad ==="
openroad -exit /dev/null >/dev/null 2>&1 || openroad -version

echo "=== Smoke Test: klayout (headless batch + pya) ==="
cat > "${TMPD}/k.py" <<'EOF'
import pya
l = pya.Layout()
c = l.create_cell("TOP")
print("KLAYOUT_PYA_OK", c.name)
EOF
klayout -b -r "${TMPD}/k.py" | grep -q "KLAYOUT_PYA_OK"

echo "=== Smoke Test: ngspice (batch DC operating point) ==="
cat > "${TMPD}/rc.sp" <<'EOF'
* Simple resistive divider smoke test
V1 in 0 DC 5.0
R1 in out 1k
R2 out 0 1k
.op
.control
run
print v(out)
quit
.endc
.end
EOF
ngspice -b "${TMPD}/rc.sp" | tee "${TMPD}/ngspice.log" | grep -q "v(out)"

echo "=== Smoke Test: agy, gemini & gemini-api CLI help ==="
if command -v agy >/dev/null 2>&1; then
    agy --version || true
    agy --help | head -n 45
    echo "  OK: agy CLI verified"
fi
if command -v gemini >/dev/null 2>&1; then
    gemini --help >/dev/null 2>&1
    echo "  OK: gemini --help succeeded"
fi
if command -v gemini-api >/dev/null 2>&1; then
    gemini-api --version
    gemini-api environments connect --help >/dev/null 2>&1
    echo "  OK: gemini-api environments connect --help succeeded"
fi

echo "=== ALL SMOKE TESTS PASSED ==="
