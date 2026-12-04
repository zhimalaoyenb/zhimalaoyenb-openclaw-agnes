#!/usr/bin/env bash
# yuanbao plugin installer for OpenClaw
#
# Supports two install modes:
#   1. npm mode (default): installs via `openclaw plugins install` from npm
#   2. tgz mode: when --tgz is provided, downloads/copies tgz and installs locally
#
# Remote install (pipe from CDN):
#   bash <(curl -fsSL https://cdn.yuanbao.com/yuanbao/install.sh) \
#     --token <token>
#
# Install from tgz (local file or URL):
#   bash install.sh --tgz /path/to/plugin.tgz --token <token>
#   bash install.sh --tgz https://cdn.example.com/plugin.tgz --token <token>
#
set -euo pipefail

# =====================================================
# 日志文件配置
# =====================================================
TIMESTAMP=$(date +"%Y%m%d_%H%M%S")
LOG_FILE="yuanbao-openclaw-install-${TIMESTAMP}.log"
LOG_PATH="${PWD}/${LOG_FILE}"

# 使用 exec 重定向所有输出到日志文件（同时保留屏幕输出）
exec > >(tee -a "$LOG_PATH")
exec 2>&1
echo "Log file: $LOG_PATH"
echo ""

# Global exit handler: cleanup temp files + always print support link
INSTALL_SUCCESS=false

on_exit() {
  local exit_code=$?
  
  # 如果安装失败且有备份，执行回滚
  if [ "$exit_code" -ne 0 ] && [ "$INSTALL_SUCCESS" = false ] && [ "$BACKUP_CREATED" = true ]; then
    rollback_on_failure
  fi
  
  # 清理安装残留的 stage 临时目录
  cleanup_install_stage_dirs
  
  # Cleanup temp directory
  [ -n "${TMP_DIR:-}" ] && rm -rf "$TMP_DIR"
  
  if [ "$exit_code" -ne 0 ]; then
    log_error ""
    log_error "Installation failed (exit code: $exit_code)"
  fi
  log ""
  log "Report issues or suggestions: "
  log "https://support.qq.com/product/705132?auto_show_post_popup=1"
  
  # 打印日志文件位置
  if [ -f "$LOG_PATH" ]; then
    log ""
    log "Full log saved to: $LOG_PATH"
  fi
}
trap on_exit EXIT

# =====================================================
# Configuration
# =====================================================
NPM_PACKAGE="${NPM_PACKAGE:-}"
TGZ_SOURCE="${TGZ_SOURCE:-}"
OPENCLAW_BIN="${OPENCLAW_BIN:-openclaw}"
NPM_BIN="${NPM_BIN:-npm}"

PLUGIN_ID="openclaw-plugin-yuanbao"

BOT_TOKEN="${BOT_TOKEN:-}"
APP_KEY="${APP_KEY:-}"
APP_SECRET="${APP_SECRET:-}"
API_DOMAIN="${API_DOMAIN:-bot.yuanbao.tencent.com}"
WS_URL="${WS_URL:-wss://bot-wss.yuanbao.tencent.com/wss/connection}"
ROUTE_ENV="${ROUTE_ENV:-}"

# Runtime
TMP_DIR=""
CONFIG_FILE=""

# 备份相关变量
BACKUP_DIR=""
CONFIG_BACKUP=""
PLUGIN_BACKUP=""
BACKUP_CREATED=false

# =====================================================
# Helpers
# =====================================================
log()       { printf "[install] %s\n" "$*"; }
log_error() { printf "[install] ERROR: %s\n" "$*" >&2; }

# Run a step function and print its elapsed time
run_step() {
  local t0 t1 ms
  t0=$(node -e "process.stdout.write(String(Date.now()))")
  "$@"
  t1=$(node -e "process.stdout.write(String(Date.now()))")
  ms=$(( t1 - t0 ))
  if [ "$ms" -lt 1000 ]; then
    log "  └─ ${ms}ms"
  else
    log "  └─ $((ms / 1000))s"
  fi
}

# Compare two dotted-numeric version strings (e.g. "2026.3.13").
# Returns 0 (true) if v1 <= v2, 1 (false) if v1 > v2.
version_lte() {
  local v1="$1" v2="$2"
  local IFS='.'
  read -ra p1 <<< "$v1"
  read -ra p2 <<< "$v2"
  local i len
  len=${#p1[@]}
  [ ${#p2[@]} -gt "$len" ] && len=${#p2[@]}
  for ((i = 0; i < len; i++)); do
    local a=${p1[$i]:-0} b=${p2[$i]:-0}
    if [ "$((10#$a))" -lt "$((10#$b))" ]; then return 0; fi
    if [ "$((10#$a))" -gt "$((10#$b))" ]; then return 1; fi
  done
  return 0  # equal → lte
}

# Auto-detect the openclaw version and pick the matching npm package spec.
# Skipped when NPM_PACKAGE is already set (env var or --npm-package flag).
resolve_npm_package() {
  if [ -n "$NPM_PACKAGE" ]; then
    return
  fi

  # Version detection skipped — always use latest.
  NPM_PACKAGE="openclaw-plugin-yuanbao@latest"
  return

  # ── version-based selection (kept for future re-enable) ──
  # local raw version
  # raw=$("$OPENCLAW_BIN" --version 2>&1 || true)
  # version=$(printf '%s' "$raw" | grep -oE '[0-9]+(\.[0-9]+)+' | head -1 || true)
  # if [ -z "$version" ]; then
  #   log "Warning: could not detect OpenClaw version, defaulting to latest"
  #   NPM_PACKAGE="openclaw-plugin-yuanbao@latest"
  #   return
  # fi
  # log "Detected OpenClaw version: $version"
  # if version_lte "$version" "2026.3.13"; then
  #   NPM_PACKAGE="openclaw-plugin-yuanbao@1.0.11"
  #   log "Using plugin package: $NPM_PACKAGE (OpenClaw <= 2026.3.13)"
  # else
  #   NPM_PACKAGE="openclaw-plugin-yuanbao@latest"
  #   log "Using plugin package: $NPM_PACKAGE (OpenClaw > 2026.3.13)"
  # fi
}

usage() { cat <<'EOF'
Usage: install.sh [options]
  --tgz <path|url>           Plugin tgz file or URL (triggers tgz install mode)
  --npm-package <spec>       npm package spec (auto-selected based on OpenClaw version)
  --token <token>            Bot token (format: "appKey:appSecret" or standalone)
  --bot-token <token>        Same as --token (alias)
  --app-key <key>            App key
  --app-secret <s>           App secret
  --api-domain <domain>      API domain
  --ws-url <url>             WebSocket URL
  --route-env <env>          Route environment (e.g., ci-677)
  -h, --help
EOF
}

# =====================================================
# Argument Parsing
# =====================================================
parse_bot_token() {
  if [ -n "$BOT_TOKEN" ] && [[ "$BOT_TOKEN" == *":"* ]]; then
    [ -z "$APP_KEY" ]    && APP_KEY="${BOT_TOKEN%%:*}"
    [ -z "$APP_SECRET" ] && APP_SECRET="${BOT_TOKEN#*:}"
    BOT_TOKEN=""
  fi
}

parse_arguments() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --tgz|--tgz-url)  TGZ_SOURCE="$2"; shift 2 ;;
      --npm-package)     NPM_PACKAGE="$2"; shift 2 ;;
      --token|--bot-token) BOT_TOKEN="$2";   shift 2 ;;
      --app-key)         APP_KEY="$2";     shift 2 ;;
      --app-secret)      APP_SECRET="$2";  shift 2 ;;
      --api-domain)      API_DOMAIN="$2";  shift 2 ;;
      --ws-url)          WS_URL="$2";      shift 2 ;;
      --route-env)       ROUTE_ENV="$2";   shift 2 ;;
      -h|--help)         usage; exit 0 ;;
      *)                 log_error "unknown arg: $1"; usage; exit 1 ;;
    esac
  done
  parse_bot_token
}

# =====================================================
# Pre-flight Checks
# =====================================================
check_dependencies() {
  for cmd in "$OPENCLAW_BIN" node; do
    command -v "$cmd" >/dev/null 2>&1 || { log_error "missing command: $cmd"; exit 1; }
  done

  # tgz mode needs additional tools
  if [ -n "$TGZ_SOURCE" ]; then
    for cmd in "$NPM_BIN" tar; do
      command -v "$cmd" >/dev/null 2>&1 || { log_error "missing command: $cmd (required for tgz install)"; exit 1; }
    done
  fi
}

# =====================================================
# Backup: 备份配置文件和插件目录
# =====================================================
backup_current_state() {
  log "backup: creating backup of current state..."
  
  # 备份到执行脚本的当前目录
  BACKUP_DIR="${PWD}/.openclaw-yuanbao-backup"
  mkdir -p "$BACKUP_DIR"
  
  # 1. 备份配置文件
  if [ -n "$CONFIG_FILE" ] && [ -f "$CONFIG_FILE" ]; then
    CONFIG_BACKUP="$BACKUP_DIR/openclaw.json"
    cp "$CONFIG_FILE" "$CONFIG_BACKUP"
    log "  config backed up: $CONFIG_BACKUP"
  else
    log "  no config file to backup"
  fi
  
  # 2. 备份插件目录（从 CONFIG_FILE 推导，避免 CLI 调用被损坏配置阻塞）
  local ext_dir=""
  if [ -n "$CONFIG_FILE" ] && [ -f "$CONFIG_FILE" ]; then
    ext_dir="$(dirname "$CONFIG_FILE")/extensions"
  fi
  
  if [ -n "$ext_dir" ] && [ -d "$ext_dir/$PLUGIN_ID" ]; then
    PLUGIN_BACKUP="$BACKUP_DIR/plugin"
    mkdir -p "$PLUGIN_BACKUP"
    cp -r "$ext_dir/$PLUGIN_ID" "$PLUGIN_BACKUP/"
    log "  plugin backed up: $PLUGIN_BACKUP/$PLUGIN_ID"
  else
    log "  no plugin directory to backup"
  fi
  
  BACKUP_CREATED=true
  log "✓ backup created: $BACKUP_DIR"
}

# =====================================================
# Rollback: 安装失败时恢复备份
# =====================================================
rollback_on_failure() {
  if [ "$BACKUP_CREATED" = false ]; then
    log_error "no backup available for rollback"
    return 1
  fi
  
  log_error ""
  log_error "Installation failed, rolling back..."
  
  # 1. 恢复配置文件
  if [ -n "$CONFIG_BACKUP" ] && [ -f "$CONFIG_BACKUP" ]; then
    if cp "$CONFIG_BACKUP" "$CONFIG_FILE" 2>/dev/null; then
      log "  ✓ config restored from: $CONFIG_BACKUP"
    else
      log_error "  ✗ failed to restore config"
    fi
  fi
  
  # 2. 恢复插件目录
  if [ -n "$PLUGIN_BACKUP" ] && [ -d "$PLUGIN_BACKUP/$PLUGIN_ID" ]; then
    local ext_dir=""
    if [ -n "$CONFIG_FILE" ] && [ -f "$CONFIG_FILE" ]; then
      ext_dir="$(dirname "$CONFIG_FILE")/extensions"
    fi
    
    if [ -n "$ext_dir" ]; then
      # 先删除新安装的失败插件
      rm -rf "$ext_dir/$PLUGIN_ID" 2>/dev/null || true
      
      # 恢复备份的插件
      if cp -r "$PLUGIN_BACKUP/$PLUGIN_ID" "$ext_dir/" 2>/dev/null; then
        log "  ✓ plugin restored to: $ext_dir/$PLUGIN_ID"
      else
        log_error "  ✗ failed to restore plugin"
      fi
    fi
  fi
  
  # 3. 重启 Gateway
  log "  restarting gateway..."
  "$OPENCLAW_BIN" gateway restart 2>/dev/null || true
  
  log ""
  log "Rollback complete. Backup kept at: $BACKUP_DIR"
}

# =====================================================
# Cleanup: 清理安装残留的 stage 临时目录
# =====================================================
cleanup_install_stage_dirs() {
  local ext_dir=""
  if [ -n "$CONFIG_FILE" ] && [ -f "$CONFIG_FILE" ]; then
    ext_dir="$(dirname "$CONFIG_FILE")/extensions"
  fi

  if [ -z "$ext_dir" ] || [ ! -d "$ext_dir" ]; then
    return 0
  fi

  local count=0
  for d in "$ext_dir"/.openclaw-install-stage-*; do
    [ -d "$d" ] || continue
    rm -rf "$d" 2>/dev/null && count=$((count + 1))
  done

  if [ "$count" -gt 0 ]; then
    log "cleanup: removed $count leftover .openclaw-install-stage-* directories"
  fi
}

# =====================================================
# Step 1: Uninstall previous version
# =====================================================
uninstall_previous() {
  local total_steps=$( [ -n "$TGZ_SOURCE" ] && echo 5 || echo 4 )
  log "step 1/${total_steps}: removing previous version (if any)..."

  # Resolve extensions directory (from CONFIG_FILE, avoid CLI which may fail on invalid config)
  local ext_dir=""
  if [ -n "$CONFIG_FILE" ] && [ -f "$CONFIG_FILE" ]; then
    ext_dir="$(dirname "$CONFIG_FILE")/extensions"
  fi

  # Remove config entries directly via node (avoid openclaw CLI errors on invalid config)
  if [ -n "$CONFIG_FILE" ] && [ -f "$CONFIG_FILE" ]; then
    CLEANUP_CONFIG_PATH="$CONFIG_FILE" \
    CLEANUP_PLUGIN_ID="$PLUGIN_ID" \
    node -e "
      const fs = require('fs');
      const configPath = process.env.CLEANUP_CONFIG_PATH;
      const pluginId = process.env.CLEANUP_PLUGIN_ID;
      try {
        const cfg = JSON.parse(fs.readFileSync(configPath, 'utf8'));
        let changed = false;
        if (cfg.channels && cfg.channels.yuanbao) { delete cfg.channels.yuanbao; changed = true; }
        if (cfg.plugins) {
          if (cfg.plugins.entries && cfg.plugins.entries[pluginId]) { delete cfg.plugins.entries[pluginId]; changed = true; }
          if (Array.isArray(cfg.plugins.allow)) {
            const idx = cfg.plugins.allow.indexOf(pluginId);
            if (idx !== -1) { cfg.plugins.allow.splice(idx, 1); changed = true; }
          }
        }
        if (changed) fs.writeFileSync(configPath, JSON.stringify(cfg, null, 2) + '\\n');
      } catch {}
    " 2>/dev/null && log "  cleaned config entries via node" || true
  fi

  # Uninstall via CLI
  "$OPENCLAW_BIN" plugins uninstall "$PLUGIN_ID" --force >/dev/null 2>&1 || true

  # Force-remove physical directory if still present
  if [ -n "$ext_dir" ] && [ -d "$ext_dir/$PLUGIN_ID" ]; then
    log "  cleaning leftover directory: $ext_dir/$PLUGIN_ID"
    rm -rf "$ext_dir/$PLUGIN_ID"
  fi

  log "✓ previous version removed"
}

# =====================================================
# Step 2a (tgz mode): Download / copy tgz
# =====================================================
fetch_package() {
  log "step 2/5: fetching plugin package..."
  if [[ "$TGZ_SOURCE" == http* ]] || [[ "$TGZ_SOURCE" == file://* ]]; then
    command -v curl >/dev/null 2>&1 || { log_error "missing command: curl"; exit 1; }
    log "  downloading: $TGZ_SOURCE"
    curl -fsSL "$TGZ_SOURCE" -o "$TMP_DIR/plugin.tgz" --progress-bar
  else
    [ -f "$TGZ_SOURCE" ] || { log_error "file not found: $TGZ_SOURCE"; exit 1; }
    log "  using local tgz: $TGZ_SOURCE"
    cp "$TGZ_SOURCE" "$TMP_DIR/plugin.tgz"
  fi

  log "✓ package fetched ($(du -h "$TMP_DIR/plugin.tgz" | cut -f1))"
}

# =====================================================
# Step 2b (tgz mode): Extract & npm install
# =====================================================
prepare_plugin() {
  log "step 3/5: extracting and installing dependencies..."

  local staged="$TMP_DIR/staged"
  mkdir -p "$staged"
  tar -xzf "$TMP_DIR/plugin.tgz" -C "$staged" --strip-components=1 --no-same-owner

  # Read plugin id from manifest
  PLUGIN_ID="$(INSTALL_STAGED="$staged" node -e "try{process.stdout.write(require(process.env.INSTALL_STAGED+'/openclaw.plugin.json').id)}catch{process.stdout.write('openclaw-plugin-yuanbao')}")"
  log "  plugin id: $PLUGIN_ID"

  # Remove peerDependencies so npm does not attempt to install/validate them
  # (openclaw is provided by the host environment, not bundled with the plugin)
  INSTALL_STAGED="$staged" node -e "
    const fs = require('fs');
    const pkgPath = process.env.INSTALL_STAGED + '/package.json';
    try {
      const pkg = JSON.parse(fs.readFileSync(pkgPath, 'utf8'));
      delete pkg.peerDependencies;
      delete pkg.peerDependenciesMeta;
      fs.writeFileSync(pkgPath, JSON.stringify(pkg, null, 2) + '\n');
    } catch {}
  "

  log "  installing npm dependencies..."
  if [ -f "$staged/package-lock.json" ]; then
    log "  using npm ci (lock file found)"
    (cd "$staged" && "$NPM_BIN" ci --omit=dev --progress=false 2>&1 | grep -v "^npm WARN")
  else
    log "  using npm install (no lock file)"
    (cd "$staged" && "$NPM_BIN" install --omit=dev --no-package-lock --progress=false 2>&1 | grep -v "^npm WARN")
  fi

  log "✓ dependencies installed"
}

# =====================================================
# Step 2 (npm mode) / Step 4 (tgz mode): Install via openclaw CLI
# =====================================================

# Fallback: download plugin tgz from Tencent mirror and install locally.
# Used when the primary `openclaw plugins install <npm-package>` fails.
install_plugin_from_mirror() {
  local tgz_dest="$TMP_DIR/${PLUGIN_ID}-mirror.tgz"
  local mirror_url=""

  log "  falling back to Tencent mirror..."

  # Resolve the exact tarball URL via `npm view` so dist-tags (e.g. "latest")
  # are translated to a real version number before constructing the filename.
  if command -v "${NPM_BIN:-npm}" >/dev/null 2>&1; then
    mirror_url=$("${NPM_BIN:-npm}" view "$NPM_PACKAGE" dist.tarball 2>/dev/null | tail -1 || true)
    # 强制使用 HTTPS 协议（某些镜像源可能返回 http）
    mirror_url="${mirror_url/#http:/https:}"
  fi

  # If npm view failed or npm is absent, construct the URL from the version token.
  # This only works when NPM_PACKAGE already contains a numeric version.
  if [ -z "$mirror_url" ]; then
    local plugin_version="${NPM_PACKAGE##*@}"
    if [[ "$plugin_version" =~ ^[0-9] ]]; then
      mirror_url="https://mirrors.cloud.tencent.com/npm/${PLUGIN_ID}/-/${PLUGIN_ID}-${plugin_version}.tgz"
    else
      log_error "cannot resolve tarball URL for '$NPM_PACKAGE' (npm unavailable and version is a dist-tag)"
      exit 1
    fi
  fi

  log "  downloading: $mirror_url"
  command -v curl >/dev/null 2>&1 || { log_error "missing command: curl (required for mirror fallback)"; exit 1; }
  curl -fsSL "$mirror_url" -o "$tgz_dest" --progress-bar || {
    log_error "failed to download from mirror: $mirror_url"
    exit 1
  }

  log "  installing from local tgz: $tgz_dest"
  "$OPENCLAW_BIN" plugins install "$tgz_dest"
}

install_plugin() {
  if [ -n "$TGZ_SOURCE" ]; then
    # tgz mode: install from local extracted path
    local step_label="step 4/5"
    local staged="$TMP_DIR/staged"
    log "$step_label: installing plugin via openclaw (from tgz)..."
    log "  source: $staged"

    "$OPENCLAW_BIN" plugins install "$staged"
    "$OPENCLAW_BIN" plugins enable "$PLUGIN_ID"
  else
    # npm mode: install from npm registry, with Tencent mirror fallback on any error
    local step_label="step 2/4"
    log "$step_label: installing plugin from npm..."
    log "  package: $NPM_PACKAGE"

    local install_exit=0
    "$OPENCLAW_BIN" plugins install "$NPM_PACKAGE" || install_exit=$?
    if [ "$install_exit" -eq 0 ]; then
      log "  ✓ installed from npm registry"
    else
      log "  npm install failed (exit: $install_exit)"
      install_plugin_from_mirror
    fi

    "$OPENCLAW_BIN" plugins enable "$PLUGIN_ID"
  fi

  log "✓ plugin installed and enabled"
}

# =====================================================
# Step 3: Add plugin to plugins.allow (trust list)
# =====================================================
allowlist_plugin() {
  local total_steps=$( [ -n "$TGZ_SOURCE" ] && echo 5 || echo 4 )
  local step_num=$( [ -n "$TGZ_SOURCE" ] && echo 5 || echo 3 )
  log "step ${step_num}/${total_steps}: adding plugin to plugins.allow..."

  local config_file="$CONFIG_FILE"

  if [ -z "$config_file" ] || [ ! -f "$config_file" ]; then
    log_error "cannot locate openclaw config file, skipping allowlist"
    return
  fi

  INSTALL_CONFIG_PATH="$config_file" \
  INSTALL_PLUGIN_ID="$PLUGIN_ID" \
  node -e "
    const fs = require('fs');
    const configPath = process.env.INSTALL_CONFIG_PATH;
    const pluginId   = process.env.INSTALL_PLUGIN_ID;

    let config = {};
    try { config = JSON.parse(fs.readFileSync(configPath, 'utf8')); } catch {}

    if (!config.plugins) config.plugins = {};
    if (!Array.isArray(config.plugins.allow)) config.plugins.allow = [];
    if (!config.plugins.allow.includes(pluginId)) {
      config.plugins.allow.push(pluginId);
      fs.writeFileSync(configPath, JSON.stringify(config, null, 2) + '\n');
      console.log('[install]   ✓ added ' + pluginId + ' to plugins.allow');
    } else {
      console.log('[install]   ✓ ' + pluginId + ' already in plugins.allow');
    }
  "
}

# =====================================================
# Step 4: Configure credentials
# =====================================================
configure_credentials() {
  # Skip if no bot token was provided
  if [ -z "$APP_KEY" ]; then
    log "skipping channel configuration (no --bot-token provided)"
    return
  fi

  log "configuring credentials..."

  local config_file="$CONFIG_FILE"

  if [ -z "$config_file" ] || [ ! -f "$config_file" ]; then
    log_error "cannot locate openclaw config file, skipping credentials"
    return
  fi

  INSTALL_CONFIG_PATH="$config_file" \
  INSTALL_PLUGIN_ID="$PLUGIN_ID" \
  INSTALL_BOT_TOKEN="$BOT_TOKEN" \
  INSTALL_APP_KEY="$APP_KEY" \
  INSTALL_APP_SECRET="$APP_SECRET" \
  INSTALL_API_DOMAIN="$API_DOMAIN" \
  INSTALL_WS_URL="$WS_URL" \
  INSTALL_ROUTE_ENV="$ROUTE_ENV" \
  node -e "
    const fs = require('fs');
    const configPath = process.env.INSTALL_CONFIG_PATH;
    const pluginId   = process.env.INSTALL_PLUGIN_ID;

    // Channel id = 'yuanbao' (matches openclaw.plugin.json channels[0])
    const channelId = 'yuanbao';

    // Collect credential fields (skip empty)
    const pluginConfig  = {};
    const channelConfig = {};

    const token     = process.env.INSTALL_BOT_TOKEN || '';
    const appKey    = process.env.INSTALL_APP_KEY || '';
    const appSecret = process.env.INSTALL_APP_SECRET || '';
    const apiDomain = process.env.INSTALL_API_DOMAIN || '';
    const wsUrl     = process.env.INSTALL_WS_URL || '';
    const routeEnv  = process.env.INSTALL_ROUTE_ENV || '';

    if (token)     pluginConfig.token = token;
    if (appKey)    channelConfig.appKey = appKey;
    if (appSecret) channelConfig.appSecret = appSecret;
    if (apiDomain) channelConfig.apiDomain = apiDomain;
    if (wsUrl)     channelConfig.wsUrl = wsUrl;
    if (routeEnv)  channelConfig.routeEnv = routeEnv;

    // Enable the channel
    channelConfig.enabled = true;

    // Deep merge helper
    function deepMerge(target, source) {
      for (const key of Object.keys(source)) {
        if (source[key] && typeof source[key] === 'object' && !Array.isArray(source[key])) {
          if (!target[key] || typeof target[key] !== 'object') target[key] = {};
          deepMerge(target[key], source[key]);
        } else {
          target[key] = source[key];
        }
      }
      return target;
    }

    // Read existing config
    let config = {};
    try { config = JSON.parse(fs.readFileSync(configPath, 'utf8')); } catch {}

    // Build patch
    const patch = {};
    if (Object.keys(pluginConfig).length) {
      patch.plugins = { entries: { [pluginId]: { config: pluginConfig } } };
    }
    if (Object.keys(channelConfig).length) {
      patch.channels = { [channelId]: channelConfig };
    }

    // Merge and write back
    deepMerge(config, patch);
    fs.writeFileSync(configPath, JSON.stringify(config, null, 2) + '\n');

    // Log what was set
    const items = [];
    if (token)     items.push('token');
    if (appKey)    items.push('appKey');
    if (appSecret) items.push('appSecret');
    if (apiDomain) items.push('apiDomain');
    if (wsUrl)     items.push('wsUrl');
    if (routeEnv)  items.push('routeEnv');
    console.log('[install]   ✓ configured: ' + items.join(', '));
  "
}

# =====================================================
# Main
# =====================================================
main() {
  parse_arguments "$@"

  log ""
  if [ -n "$TGZ_SOURCE" ]; then
    log "🦞 YuanBao OpenClaw Plugin Installer (tgz)"
  else
    log "🦞 YuanBao OpenClaw Plugin Installer (npm)"
  fi
  log ""

  check_dependencies
  resolve_npm_package

  # Create temp directory (needed for tgz mode, harmless otherwise)
  TMP_DIR="$(mktemp -d)"

  # Resolve config file path once and cache it
  CONFIG_FILE=$("$OPENCLAW_BIN" config file 2>/dev/null | tail -1 || echo "")
  CONFIG_FILE="${CONFIG_FILE/#\~/$HOME}"
  # Normalize Windows backslashes → forward slashes so paths survive
  # bash → node -e string interpolation (backslashes are swallowed by JS)
  CONFIG_FILE="${CONFIG_FILE//\\//}"

  # Fallback: when config is invalid, CLI may output error text instead of path.
  # Detect and fall back to the well-known default location.
  if [ -z "$CONFIG_FILE" ] || [ ! -f "$CONFIG_FILE" ]; then
    local default_cfg="$HOME/.openclaw/openclaw.json"
    if [ -f "$default_cfg" ]; then
      CONFIG_FILE="$default_cfg"
      log "  config file resolved via fallback: $CONFIG_FILE"
    fi
  fi

  # If config exists but is invalid, run doctor --fix before proceeding
  if [ -n "$CONFIG_FILE" ] && [ -f "$CONFIG_FILE" ]; then
    if ! "$OPENCLAW_BIN" config file >/dev/null 2>&1; then
      log "  detected invalid config, running openclaw doctor --fix..."
      "$OPENCLAW_BIN" doctor --fix >/dev/null 2>&1 || true
    fi
  fi

  local total_t0
  total_t0=$(node -e "process.stdout.write(String(Date.now()))")

  # 清理之前安装残留的 stage 临时目录
  cleanup_install_stage_dirs

  # 创建备份（在卸载之前）
  backup_current_state

  run_step uninstall_previous

  if [ -n "$TGZ_SOURCE" ]; then
    # tgz mode: fetch → prepare → install
    run_step fetch_package
    run_step prepare_plugin
  fi

  run_step install_plugin
  run_step allowlist_plugin
  run_step configure_credentials

  # 标记安装成功（防止回滚）
  INSTALL_SUCCESS=true

  log ""
  log "✅ Installation complete! (total: $(( ($(node -e "process.stdout.write(String(Date.now()))") - total_t0) / 1000 ))s)"
  log ""

  # Try to restart gateway automatically
  log "Restarting OpenClaw gateway to load the plugin..."
  "$OPENCLAW_BIN" gateway restart 2>/dev/null || true
  log ""
  log "If the gateway did not restart, run manually:"
  log "  $ openclaw gateway stop"
  log "  $ openclaw gateway"
  log ""
}

main "$@"
