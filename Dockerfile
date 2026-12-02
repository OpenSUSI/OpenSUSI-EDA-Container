# ==============================================================================
# OpenSUSI Standard Open-Source EDA + AI Execution Container (v0.3.0)
# Scope : Generic, PDK-agnostic, MPW-shuttle-agnostic EDA + Antigravity/Gemini toolchain
# Tools : OpenROAD (+ OpenSTA), Yosys, KLayout, Icarus Verilog, ngspice,
#         Python 3, ripgrep, gemini-api CLI (Antigravity Self-Hosted Environment),
#         Node.js 22 LTS, @google/gemini-cli (Vertex AI), gcloud
# Note  : Deliberately excludes PDK files and MPW shuttle frame integration
#         assets, which vary per PDK and per MPW shuttle and are supplied at
#         runtime by the Aggregation Site repository / GCS PDK mount.
# ==============================================================================

ARG BASE_IMAGE=openroad/orfs:latest
ARG GEMINI_API_CLI_VERSION=v0.5.0

# ------------------------------------------------------------------------------
# Stage 0: Build pinned gemini-api CLI with fix for google-gemini/gemini-api-cli#253
# (v0.5.0 ignores event_type "function_call" in environments connect; remove patch once v0.5.1 ships)
# ------------------------------------------------------------------------------
FROM golang:1.25-bookworm AS gapi-builder
ARG GEMINI_API_CLI_VERSION=v0.5.0
ENV GOTOOLCHAIN=auto \
    CGO_ENABLED=0
RUN set -eux; \
    git clone --depth 1 --branch "${GEMINI_API_CLI_VERSION}" \
        https://github.com/google-gemini/gemini-api-cli.git /src; \
    cd /src; \
    sed -i 's/case "function_invocation":/case "function_invocation", "function_call":/' \
        internal/cli/custom/envruntime/wire.go; \
    grep -q 'case "function_invocation", "function_call":' internal/cli/custom/envruntime/wire.go; \
    mkdir -p /out; \
    go build -ldflags="-s -w -X main.version=${GEMINI_API_CLI_VERSION}+fix253" \
        -o /out/gemini-api ./cmd/gemini-api

FROM ${BASE_IMAGE}

ARG IMAGE_VERSION=v0.4.0
ARG KLAYOUT_VERSION=0.30.13
ARG NODE_MAJOR=22
ARG INSTALL_GEMINI_CLI=false
ARG GEMINI_CLI_VERSION=latest
ARG INSTALL_GEMINI_API_CLI=true
ARG GEMINI_API_CLI_VERSION=v0.5.0
ARG INSTALL_AGY_CLI=true
ARG INSTALL_GCLOUD=true

LABEL org.opencontainers.image.title="OpenSUSI Standard EDA + AI Container" \
      org.opencontainers.image.description="PDK-agnostic open-source EDA & Antigravity container (OpenROAD, Yosys, KLayout, iverilog, ngspice, agy CLI, gemini-api) for OpenSUSI x Google Aggregation-Site Chip Design Platform" \
      org.opencontainers.image.version="${IMAGE_VERSION}" \
      org.opencontainers.image.licenses="Apache-2.0"

USER root
ENV DEBIAN_FRONTEND=noninteractive \
    QT_QPA_PLATFORM=offscreen \
    XDG_RUNTIME_DIR=/tmp \
    GEMINI_TELEMETRY_ENABLED=false \
    GEMINI_CLI_TRUST_WORKSPACE=true \
    OPENSUSI_EDA_CONTAINER_VERSION="${IMAGE_VERSION}" \
    PATH="/OpenROAD-flow-scripts/tools/install/OpenROAD/bin:/OpenROAD-flow-scripts/tools/install/yosys/bin:/usr/local/bin:/usr/bin:/bin"

# 1. Core utilities, Icarus Verilog, ngspice, and Python runtime
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        git \
        gnupg \
        iverilog \
        jq \
        ngspice \
        python3 \
        python3-yaml \
        ripgrep \
        tar \
        wget && \
    rm -rf /var/lib/apt/lists/*

# 2. Install pinned KLayout (.deb matching base image Ubuntu LTS release)
RUN set -eux; \
    . /etc/os-release; \
    UBUNTU_MAJOR="${VERSION_ID%%.*}"; \
    DEB="klayout_${KLAYOUT_VERSION}-1_amd64.deb"; \
    URL="https://www.klayout.org/downloads/Ubuntu-${UBUNTU_MAJOR}/${DEB}"; \
    wget -q "${URL}" -O "/tmp/${DEB}"; \
    apt-get update; \
    apt-get install -y --no-install-recommends "/tmp/${DEB}"; \
    rm -f "/tmp/${DEB}"; \
    rm -rf /var/lib/apt/lists/*

# 3. Install Node.js LTS & Google Gemini CLI (@google/gemini-cli) for remote Vertex AI chip design
RUN set -eux; \
    if [ "${INSTALL_GEMINI_CLI}" = "true" ]; then \
        mkdir -p /etc/apt/keyrings; \
        curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
            | gpg --dearmor -o /etc/apt/keyrings/nodesource.gpg; \
        echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_${NODE_MAJOR}.x nodistro main" \
            > /etc/apt/sources.list.d/nodesource.list; \
        apt-get update; \
        apt-get install -y --no-install-recommends nodejs; \
        npm install -g "@google/gemini-cli@${GEMINI_CLI_VERSION}"; \
        npm cache clean --force; \
        rm -rf /root/.npm /var/lib/apt/lists/*; \
    fi

# 3b. Install pinned google-gemini/gemini-api-cli (built with fix for issue #253)
COPY --from=gapi-builder /out/gemini-api /usr/local/bin/gemini-api
RUN chmod +x /usr/local/bin/gemini-api

# 3c. Install official Google Antigravity CLI (`agy`) for Headless OpenEDA & ClosedEDA execution
RUN set -eux; \
    if [ "${INSTALL_AGY_CLI}" = "true" ]; then \
        curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 \
            https://antigravity.google/cli/install.sh \
            | bash -s -- --dir /usr/local/bin; \
        chmod +x /usr/local/bin/agy; \
        rm -rf /root/.cache/antigravity; \
    fi

# 4. Install Google Cloud CLI for GCP Cloud Batch GCS staging (optional)
RUN set -eux; \
    if [ "${INSTALL_GCLOUD}" = "true" ]; then \
        curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg \
            | gpg --dearmor -o /usr/share/keyrings/cloud.google.gpg; \
        echo "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" \
            > /etc/apt/sources.list.d/google-cloud-sdk.list; \
        apt-get update; \
        apt-get install -y --no-install-recommends google-cloud-cli; \
        rm -rf /var/lib/apt/lists/*; \
    fi

# 5. Ensure standard symlinks in /usr/local/bin (works regardless of base PATH)
RUN set -eux; \
    for bin_dir in \
        /OpenROAD-flow-scripts/tools/install/OpenROAD/bin \
        /OpenROAD-flow-scripts/tools/install/yosys/bin; do \
        if [ -d "${bin_dir}" ]; then \
            for tool in openroad yosys yosys-abc; do \
                if [ -x "${bin_dir}/${tool}" ] && [ ! -e "/usr/local/bin/${tool}" ]; then \
                    ln -s "${bin_dir}/${tool}" "/usr/local/bin/${tool}"; \
                fi; \
            done; \
        fi; \
    done

# 6. Install OpenSUSI container helper scripts & record immutable tool versions
COPY entrypoint.sh /opt/opensusi/entrypoint.sh
COPY scripts/dump_versions.sh /opt/opensusi/scripts/dump_versions.sh
COPY scripts/smoke_test.sh /opt/opensusi/scripts/smoke_test.sh

RUN chmod +x /opt/opensusi/entrypoint.sh \
             /opt/opensusi/scripts/dump_versions.sh \
             /opt/opensusi/scripts/smoke_test.sh && \
    /opt/opensusi/scripts/dump_versions.sh > /etc/opensusi-eda-versions.json && \
    /opt/opensusi/scripts/smoke_test.sh

WORKDIR /work
ENTRYPOINT ["/opt/opensusi/entrypoint.sh"]
CMD []
