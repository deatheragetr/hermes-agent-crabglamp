#!/usr/bin/env bash
#
# Hermes Agent entrypoint for CrabGlamp App VMs.
#
# Responsibilities:
#   1. Force the `local` terminal backend (the only one that works on an App VM —
#      docker/ssh/modal/singularity all need host/socket access the App VM
#      sandbox does not grant).
#   2. Wire DASHBOARD_PASSWORD into Hermes's BUILT-IN username/password auth gate
#      (the bundled plugins/dashboard_auth/basic provider). No external proxy.
#   3. Start the messaging gateway in the background.
#   4. Run the web dashboard in the foreground (it owns PID 1's fate via exec),
#      bound to the CrabGlamp ingress port so the auth gate engages.
set -euo pipefail

# ----------------------------------------------------------------------------
# 1. Terminal backend — MUST be `local` on a CrabGlamp App VM.
# ----------------------------------------------------------------------------
export TERMINAL_ENV="${TERMINAL_ENV:-local}"
if [ "${TERMINAL_ENV}" != "local" ]; then
  echo "WARN: TERMINAL_ENV=${TERMINAL_ENV} — App VMs only support 'local'. Forcing 'local'." >&2
  export TERMINAL_ENV="local"
fi

# ----------------------------------------------------------------------------
# 2. Dashboard auth gate (native Hermes provider — NOT an external proxy).
# ----------------------------------------------------------------------------
# CrabGlamp publishes this service on a public URL, and the dashboard stores API
# keys + session data, so an auth gate is mandatory. Hermes engages its gate
# automatically on a non-loopback bind when a provider is registered; the
# username/password provider registers when these env vars are present.
DASHBOARD_PASSWORD="${DASHBOARD_PASSWORD:-}"
if [ -z "${DASHBOARD_PASSWORD}" ]; then
  echo "FATAL: DASHBOARD_PASSWORD is not set. Refusing to start an unauthenticated" >&2
  echo "       dashboard on a public URL. Set DASHBOARD_PASSWORD in the App VM env." >&2
  exit 1
fi

export HERMES_DASHBOARD_BASIC_AUTH_USERNAME="${DASHBOARD_USER:-admin}"
export HERMES_DASHBOARD_BASIC_AUTH_PASSWORD="${DASHBOARD_PASSWORD}"

# Stable session-signing secret so logins survive container restarts/redeploys.
# If the operator didn't supply one, derive a deterministic per-instance secret
# from the password + a stable marker and persist it under the data volume, so
# it's the same across restarts (a random per-process secret would log everyone
# out on every restart — documented upstream behaviour).
HERMES_HOME="${HERMES_HOME:-/root/.hermes}"
SECRET_FILE="${HERMES_HOME}/.dashboard_auth_secret"
if [ -z "${HERMES_DASHBOARD_BASIC_AUTH_SECRET:-}" ]; then
  if [ -s "${SECRET_FILE}" ]; then
    HERMES_DASHBOARD_BASIC_AUTH_SECRET="$(cat "${SECRET_FILE}")"
  else
    mkdir -p "${HERMES_HOME}"
    HERMES_DASHBOARD_BASIC_AUTH_SECRET="$(openssl rand -base64 48 2>/dev/null || head -c 48 /dev/urandom | base64)"
    printf '%s' "${HERMES_DASHBOARD_BASIC_AUTH_SECRET}" > "${SECRET_FILE}"
    chmod 600 "${SECRET_FILE}"
  fi
  export HERMES_DASHBOARD_BASIC_AUTH_SECRET
fi

# ----------------------------------------------------------------------------
# 3. Dashboard bind config — listen on the CrabGlamp ingress port.
# ----------------------------------------------------------------------------
# CrabGlamp routes its public edge to this service's ingress port. Bind the
# dashboard there directly (non-loopback → auth gate engages). We do NOT pass
# --insecure: that would DISABLE the gate.
DASHBOARD_PORT="${DASHBOARD_PORT:-8080}"
export HERMES_DASHBOARD_HOST="0.0.0.0"
export HERMES_DASHBOARD_PORT="${DASHBOARD_PORT}"

# ----------------------------------------------------------------------------
# 4. Launch.
# ----------------------------------------------------------------------------
shutdown() {
  echo "Shutting down Hermes..." >&2
  # Kill the background gateway if it's still alive.
  [ -n "${GATEWAY_PID:-}" ] && kill "${GATEWAY_PID}" 2>/dev/null || true
}
trap shutdown TERM INT

echo "Starting Hermes gateway (messaging) in the background..."
hermes gateway run &
GATEWAY_PID=$!

echo "Starting Hermes dashboard on 0.0.0.0:${DASHBOARD_PORT} (auth gate: username/password)..."
# exec so the dashboard becomes the process tini waits on; its exit code becomes
# the container exit code.
exec hermes dashboard --host 0.0.0.0 --port "${DASHBOARD_PORT}" --no-open
