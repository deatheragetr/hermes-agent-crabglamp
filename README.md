# Hermes Agent on CrabGlamp App VMs

Deploy [Hermes Agent](https://github.com/NousResearch/hermes-agent) (the self-improving AI agent by [Nous Research](https://nousresearch.com)) to a [CrabGlamp](https://crabglamp.dev) **App VM** as a docker-compose stack, with a password-protected web dashboard and persistent storage.

> **Community / unofficial template.** Not affiliated with Nous Research or CrabGlamp. It packages upstream Hermes for CrabGlamp's container PaaS.
>
> **Not yet validated on a real deploy.** This template is built from a careful read of the upstream sources, but the first deploy is the test. See [Uncertainties](#uncertainties-the-first-deploy-needs-to-shake-out) before you rely on it.

## What you get

One container that runs both halves of Hermes together:

- the **messaging gateway** (`hermes gateway run`) — talk to your agent from Telegram / Discord / Slack, and
- the **web dashboard** (`hermes dashboard`) — manage models, API keys, sessions, memory, and cron jobs from your browser,

behind Hermes's **built-in username/password login**, on a public TLS URL, with all state on a named volume that survives restarts and redeploys.

## Deploy

In CrabGlamp:

1. **Create an App VM → Compose stack → Public git URL** and point it at this repo:
   `https://github.com/deatheragetr/hermes-agent-crabglamp`
2. Set the **ingress service** to `hermes` and the **ingress port** to `8080`.
3. In the App VM **environment**, set:
   - `DASHBOARD_PASSWORD` — **required**; the dashboard login password (username defaults to `admin`).
   - `OPENROUTER_API_KEY` — an LLM key (or use OpenAI / Anthropic — see [`.env.example`](.env.example)).
   - *(optional)* `LLM_MODEL` — defaults to `openai/gpt-4o-mini`.
4. **Deploy.** CrabGlamp clones the repo, builds the image, and publishes the `hermes` service on your App VM's public URL.

| Deploy value | Setting |
| --- | --- |
| Deploy kind | Compose stack → **Public git URL** |
| Git URL | this repo |
| **Ingress service** | `hermes` |
| **Ingress port** | `8080` |
| Required env | `DASHBOARD_PASSWORD`, one LLM key (e.g. `OPENROUTER_API_KEY`) |
| Optional env | `LLM_MODEL`, `DASHBOARD_USER`, messaging tokens, tool keys |

When it's up, open the App VM URL, log in with `admin` + your `DASHBOARD_PASSWORD`, then add channels / change the model from the dashboard.

## First use

1. **Open the URL and log in** (`admin` / `DASHBOARD_PASSWORD`).
2. **Confirm your LLM key** under **Config / API Keys** (it's already set from env if you provided it).
3. **Connect a channel (optional)** — e.g. create a Telegram bot with [@BotFather](https://t.me/BotFather), set `TELEGRAM_BOT_TOKEN` (and `GATEWAY_ALLOW_ALL_USERS=true` or `TELEGRAM_ALLOWED_USERS=<your id>`) in the App VM env, and redeploy. Message the bot to talk to your agent.

## CrabGlamp App VM specifics

- **Terminal backend is `local` (baked in).** Hermes can run shell commands via several backends, but on an App VM only `local` works — `docker`, `ssh`, `modal`, and `singularity` all need host or Docker-socket access the App VM sandbox does not grant. `TERMINAL_ENV=local` is forced in [`entrypoint.sh`](entrypoint.sh). There is no separate shell/terminal backend container.
- **Persistence is the `hermes-data` named volume**, mounted at `/root/.hermes`. Your config, sessions, memories, skills, API keys, and the dashboard session secret live there. It **survives restart and redeploy**, and is **lost when the App VM is destroyed**. (It's the only volume — App VMs reject host bind mounts.)
- **The first build is heavy.** It clones the Hermes monorepo, installs the full Python dependency set, builds the React dashboard with Node, and downloads a headless Chromium — expect **several minutes** on the first deploy. Later redeploys reuse cached layers and are faster.
- **No host ports are bound.** CrabGlamp publishes the `hermes` ingress service itself; the compose file declares no `ports:` and no forbidden constructs (no `network_mode: host`, `privileged`, `cap_add`/`devices`, Docker socket, or absolute-host bind mounts), so it passes CrabGlamp's compose security gate.

## How the auth works (and why there's no nginx)

Hermes's dashboard stores API keys and session data, so it must be gated on a public URL. **Hermes v2026.6.5 ships its own dashboard auth gate** (the bundled `plugins/dashboard_auth/basic` username/password provider). When the dashboard binds to a non-loopback address with that provider configured, it engages the gate automatically — it redirects to a login page before any protected route **and** gates the chat WebSocket with single-use tickets.

So this template binds the dashboard **directly** to the ingress port `8080` and feeds `DASHBOARD_PASSWORD` into `HERMES_DASHBOARD_BASIC_AUTH_PASSWORD`. There is **no** separate nginx / reverse-proxy auth layer — a dumb proxy in front would break the dashboard's WebSocket auth handshake. We never pass `--insecure` (which would *disable* the gate).

> Upstream notes the bundled username/password provider is best for a trusted-network / behind-a-VPN backend rather than direct public-internet exposure. For a hardened public deploy, Hermes also supports OAuth (Nous Portal) and self-hosted OIDC providers — see the upstream [Web Dashboard → Authentication](https://hermes-agent.nousresearch.com/docs/user-guide/features/web-dashboard) docs. This template uses the password provider for a one-value (`DASHBOARD_PASSWORD`) setup; use a long, unique password.

## Pinned version

This template builds Hermes from source at a **pinned release tag**, set by the `HERMES_REF` build arg in the [`Dockerfile`](Dockerfile):

```
ARG HERMES_REF=v2026.6.5
```

To move to a newer release, change that one line to a tag from the [Hermes releases](https://github.com/NousResearch/hermes-agent/releases) and redeploy.

## Configuration

See [`.env.example`](.env.example) for every supported variable (LLM providers, messaging channels, tool keys). On CrabGlamp you set these in the App VM env, not in a committed file.

## Uncertainties (the first deploy needs to shake out)

This is **not tested end-to-end**. Watch these during the first deploy:

- **Dashboard build step.** Upstream's `web/` workspace `npm run build` (`tsc -b && vite build`) emits the bundle that `hermes dashboard` serves from `HERMES_WEB_DIST=hermes_cli/web_dist`. This template runs that build directly (the official image builds it inside its s6 layout, which this image does not replicate). If the dashboard serves a blank/stale page, the build target or `HERMES_WEB_DIST` path may need adjusting for the pinned tag.
- **`hermes dashboard` flags on the pinned tag.** This template uses `--host 0.0.0.0 --port 8080 --no-open`. Those flags match `v2026.6.5`; verify if you bump `HERMES_REF`.
- **Auth-gate engagement.** The gate engages on a non-loopback bind with the provider configured. From the running container you can confirm with `curl -s http://127.0.0.1:8080/api/status` — it should report `auth_required: true` and `"basic"` in the providers list. If it shows `auth_required: false`, the basic-auth env vars didn't load.
- **Gateway-without-channels noise.** `hermes gateway run` starts even with no messaging tokens; it should idle quietly. If it crash-loops on a missing channel, set at least one channel token or check the dashboard's gateway status.
- **`uv pip install -e ".[all,messaging]"`** pulls a large dependency set; if a native wheel fails to build, the build log will show which system package is missing.

## Credits & license

- **[NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent)** — the agent this deploys. MIT licensed.
- **[mazshakibaii/hermes-agent-railway](https://github.com/mazshakibaii/hermes-agent-railway)** — a proven Railway deploy wrapper that inspired this template's overall shape (build-from-source + a password-gated dashboard). That repo carries **no license**, so **none of its code is reused here** — this template's `Dockerfile`, `entrypoint.sh`, and compose file are original work, and the auth is Hermes's own built-in gate rather than that repo's custom proxy.

This template is licensed [MIT](LICENSE) © 2026 Thomas Deatherage. Hermes Agent itself remains under its own [MIT license](https://github.com/NousResearch/hermes-agent/blob/main/LICENSE).
