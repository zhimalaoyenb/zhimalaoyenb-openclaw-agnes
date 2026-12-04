# zhimalaoyenb-openclaw-agnes

An **OpenClaw agent** driven by the free `deepseek-v4.1-flash-free` model from
[100milionseek](https://100milionseek.top) (100M tokens/day, OpenAI-compatible),
and connected to **Tencent YuanBao (元宝)** as a chat channel.

> The original workflow only launched a gateway with unconfigured Agnes/Kimi
> secrets and slept for ~4.6h doing nothing (its runs were failing). This repo
> now runs a working agent with real channels and visible output.

## What it does

On every schedule (every 5 hours) and on manual dispatch, the workflow:

1. Installs OpenClaw on a fresh runner.
2. Writes a config pointing the agent at the 100milionseek OpenAI-compatible endpoint.
3. Installs the official `openclaw-plugin-yuanbao` plugin and connects the agent
   to your YuanBao bot (token from a repo Secret, never in a file).
4. Starts the gateway (`openclaw gateway run`, verified healthy on port 18789)
   and runs an agent smoke test.
5. Generates a short technical post and commits it under `posts/`.

## YuanBao bot channel

The bot token lives in the repo Secret `YUANBAO_BOT_TOKEN`. On each run the
installer configures the `yuanbao` channel, and the gateway connects to
`wss://bot-wss.yuanbao.tencent.com` — so you can talk to the agent from inside
the YuanBao app.

## API key

The 100milionseek key is embedded in the workflow so the repo works out of the
box. To move it to a Secret instead: add a repo Secret named `HMS_API_KEY` and
remove the `apiKey` line from the config in `.github/workflows/openclaw.yml`.

## Manual run

Go to **Actions → OpenClaw Agent (100milionseek) → Run workflow**.
