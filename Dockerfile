# Hermes Agent — CrabGlamp App VM build
#
# Builds Hermes Agent (https://github.com/NousResearch/hermes-agent) from source
# at a PINNED release tag, installs the `hermes` CLI, and builds the React web
# dashboard. The image is then run by docker-compose on a CrabGlamp App VM.
#
# Design note (read this before "fixing" the auth):
#   Hermes v2026.6.5 has a BUILT-IN dashboard auth gate (the bundled
#   plugins/dashboard_auth/basic provider). When the dashboard binds to a
#   non-loopback address it engages that gate automatically and redirects to a
#   login page before any protected route — and it also gates the chat
#   WebSocket with single-use tickets. So we do NOT need (and must not add) a
#   separate nginx/basic-auth proxy in front: a dumb proxy would break the WS
#   auth handshake. We bind the dashboard straight to the ingress port and feed
#   DASHBOARD_PASSWORD into HERMES_DASHBOARD_BASIC_AUTH_PASSWORD. See README.

# ---- Pinned upstream version -------------------------------------------------
# Bump this single ARG to move to a newer Hermes release. Tags:
#   https://github.com/NousResearch/hermes-agent/releases
ARG HERMES_REF=v2026.6.5

# uv + Python 3.11 base (matches Hermes's documented contributor toolchain).
FROM python:3.11-slim-bookworm

ARG HERMES_REF

ENV PYTHONUNBUFFERED=1 \
    DEBIAN_FRONTEND=noninteractive \
    # Keep Playwright browsers outside the data volume so the build-time
    # install survives the /root/.hermes volume overlay at runtime.
    PLAYWRIGHT_BROWSERS_PATH=/opt/hermes-playwright

# System deps: git (clone), ripgrep/ffmpeg (Hermes tools), build toolchain
# (native wheels: libolm for Matrix, python-dev for C extensions), tini (clean
# PID 1 signal handling), procps (ps for liveness checks), Node 22 (dashboard
# build), and uv (Python project install).
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl git tini procps \
        ripgrep ffmpeg \
        gcc g++ make cmake python3-dev libffi-dev libolm-dev \
    && curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && rm -rf /var/lib/apt/lists/*

# uv (Astral) — installs to /root/.local/bin
RUN curl -LsSf https://astral.sh/uv/install.sh | sh
ENV PATH="/root/.local/bin:${PATH}"

# ---- Clone Hermes at the pinned tag -----------------------------------------
# --depth 1 on the exact tag keeps the clone small. Submodules are pulled
# because some bundled assets live in submodules.
RUN git clone --depth 1 --branch "${HERMES_REF}" --recurse-submodules \
        https://github.com/NousResearch/hermes-agent.git /opt/hermes-agent

WORKDIR /opt/hermes-agent

# ---- Python install ----------------------------------------------------------
# Create the managed venv and install Hermes with the `all` extra (the handpicked
# production extra set) plus messaging adapters so Telegram/Discord/Slack work
# without a runtime lazy-install (often blocked in containers).
ENV VIRTUAL_ENV=/opt/hermes-agent/.venv
RUN uv venv "${VIRTUAL_ENV}" --python 3.11 \
    && uv pip install --python "${VIRTUAL_ENV}/bin/python" -e ".[all,messaging]"
ENV PATH="${VIRTUAL_ENV}/bin:${PATH}"

# Install the headless Chromium shell for the browser tool (best-effort: the
# agent still runs without it, it just can't drive a local browser).
RUN npx --yes playwright install --with-deps chromium --only-shell || \
    echo "WARN: playwright chromium install failed; browser tool will be unavailable"

# ---- Build the React web dashboard ------------------------------------------
# `hermes dashboard` serves a prebuilt bundle from HERMES_WEB_DIST
# (hermes_cli/web_dist). The web/ workspace's `npm run build` (tsc -b && vite
# build) produces that bundle. Build it at image-build time so the dashboard is
# ready immediately at runtime.
ENV HERMES_WEB_DIST=/opt/hermes-agent/hermes_cli/web_dist
RUN cd web \
    && npm install --no-audit --no-fund \
    && npm run build

# ---- Runtime layout ----------------------------------------------------------
# Hermes stores all state under ~/.hermes (HERMES_HOME). The compose file mounts
# a named volume there. Pre-seed the default config so the dashboard has
# something to edit on first boot. `cli-config.yaml.example` is the upstream
# default config template.
ENV HERMES_HOME=/root/.hermes
RUN mkdir -p /root/.hermes \
    && if [ -f cli-config.yaml.example ]; then cp cli-config.yaml.example /root/.hermes/config.yaml; fi \
    && touch /root/.hermes/.env

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

# tini as PID 1 reaps the gateway + dashboard child processes and forwards
# signals so `docker stop` shuts the stack down cleanly.
ENTRYPOINT ["/usr/bin/tini", "--", "/entrypoint.sh"]
