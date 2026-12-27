#!/usr/bin/env bash
# ==============================================================================
#  Autohost Agent — Installer & Auto-configurator
#  Usage:
#    curl -fsSL https://raw.githubusercontent.com/autohost-systems/autohost-agent/main/scripts/install.sh | bash
#
#  Optional environment variables:
#    AUTOHOST_API_URL   — API URL (default: https://api.autohost.systems)
#    AUTOHOST_GRPC_ADDRESS — gRPC host:port (default: the API host, port 9090)
#    AUTOHOST_TOKEN     — Node token. Without it the service is installed but not started until the
#                         node is enrolled (autohost enroll link / autohost up)
#    AUTOHOST_NODE_ID   — Node ID (default: hostname)
#    AUTOHOST_TAGS      — Comma-separated tags (e.g. "production,web")
#    VERSION            — Specific version (e.g. v0.2.0)
#    BIN_DIR            — Where the binary is installed (default: /usr/local/bin)
# ==============================================================================
set -euo pipefail

REPO="autohost-systems/autohost-agent"
BIN_NAME="autohost-agent"
SERVICE_NAME="autohost-agent"
CONFIG_DIR="/etc/autohost"
CONFIG_FILE="${CONFIG_DIR}/config.yaml"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
AGENT_USER="autohost"

VERSION="${VERSION:-}"
BIN_DIR="${BIN_DIR:-/usr/local/bin}"

# ──────────────────────────────────────────────
# Helpers
# ──────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
log_info()  { echo -e "${CYAN}ℹ️  $*${NC}"; }
log_ok()    { echo -e "${GREEN}✅ $*${NC}"; }
log_warn()  { echo -e "${YELLOW}⚠️  $*${NC}"; }
log_error() { echo -e "${RED}❌ $*${NC}" >&2; }

require_root() {
  if [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1; then
      SUDO="sudo"
    else
      log_error "Root privileges are required. Install sudo or run as root."
      exit 1
    fi
  else
    SUDO=""
  fi
}

# ──────────────────────────────────────────────
# OS / ARCH detection
# ──────────────────────────────────────────────
OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
ARCH_RAW="$(uname -m)"
case "$ARCH_RAW" in
  x86_64|amd64)   ARCH="amd64" ;;
  aarch64|arm64)  ARCH="arm64" ;;
  *) log_error "Unsupported architecture: $ARCH_RAW"; exit 1 ;;
esac

if [ "$OS" != "linux" ]; then
  log_error "The agent only supports Linux."
  exit 1
fi

TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

ua() { echo "autohost-agent-installer/1.0 (+https://github.com/${REPO})"; }

sha256_cmd() {
  if command -v sha256sum >/dev/null 2>&1; then echo "sha256sum";
  elif command -v shasum >/dev/null 2>&1; then echo "shasum -a 256";
  else echo ""; fi
}

# ──────────────────────────────────────────────
# Release download
# ──────────────────────────────────────────────
# Resolve the latest tag from the github.com redirect (/releases/latest ->
# /releases/tag/<tag>) instead of api.github.com, which allows only 60 anonymous
# requests per hour per IP and fails when several nodes share one.
fetch_latest_tag() {
  local url
  url="$(curl -fsSIL -o /dev/null -w '%{url_effective}' -H "User-Agent: $(ua)" \
    "https://github.com/${REPO}/releases/latest")" || return 1
  case "$url" in
    */releases/tag/*) echo "${url##*/}" ;;
    *) return 1 ;;
  esac
}

download_release() {
  local tag="$1"
  local asset="${BIN_NAME}-${OS}-${ARCH}"
  local url_bin="https://github.com/${REPO}/releases/download/${tag}/${asset}"
  local url_sum="https://github.com/${REPO}/releases/download/${tag}/checksums_${tag#v}.txt" # GoReleaser drops the "v"

  log_info "Downloading binary: $url_bin"
  curl -fLsS -H "User-Agent: $(ua)" -o "${TMP_DIR}/${BIN_NAME}" "$url_bin"

  log_info "Downloading checksums: $url_sum"
  curl -fLsS -H "User-Agent: $(ua)" -o "${TMP_DIR}/checksums.txt" "$url_sum" || {
    log_error "Could not download the checksums file."
    exit 1
  }

  local shacmd
  shacmd="$(sha256_cmd)"
  if [ -n "$shacmd" ]; then
    log_info "Verifying checksum..."
    (
      cd "$TMP_DIR"
      expected="$(grep -E "[[:space:]]${asset}$" checksums.txt | awk '{print $1}' || true)"
      if [ -z "${expected}" ]; then
        log_error "No checksum found for ${asset}."
        exit 1
      else
        actual="$($shacmd "${BIN_NAME}" | awk '{print $1}')"
        if [ "$expected" != "$actual" ]; then
          log_error "Invalid checksum. Expected: ${expected}  Actual: ${actual}"
          exit 1
        fi
        log_ok "Checksum verified."
      fi
    )
  fi
}

install_from_release() {
  local tag
  if [ -n "${VERSION}" ]; then
    tag="${VERSION}"
  else
    log_info "Fetching the latest version..."
    tag="$(fetch_latest_tag || true)"
    if [ -z "${tag:-}" ]; then
      log_warn "No published releases, or GitHub did not respond."
      return 1
    fi
  fi
  log_info "Version to install: ${tag}"
  download_release "${tag}"
  chmod +x "${TMP_DIR}/${BIN_NAME}"
  $SUDO mv "${TMP_DIR}/${BIN_NAME}" "${BIN_DIR}/${BIN_NAME}"
  log_ok "Binary installed to ${BIN_DIR}/${BIN_NAME}"
}

install_from_source() {
  log_info "Building from source..."
  if ! command -v go >/dev/null 2>&1; then
    log_error "Go is required to build from source."
    exit 1
  fi
  local tmp_src="${TMP_DIR}/src"
  mkdir -p "$tmp_src"
  if command -v git >/dev/null 2>&1; then
    git clone --depth=1 "https://github.com/${REPO}.git" "$tmp_src"
  else
    log_error "git not found: cannot build from source."
    exit 1
  fi
  (
    cd "$tmp_src"
    local ver="${VERSION:-dev}"
    go build -ldflags "-s -w -X main.Version=${ver}" -o "${TMP_DIR}/${BIN_NAME}" cmd/agent/main.go
  )
  chmod +x "${TMP_DIR}/${BIN_NAME}"
  $SUDO mv "${TMP_DIR}/${BIN_NAME}" "${BIN_DIR}/${BIN_NAME}"
  log_ok "Binary built and installed to ${BIN_DIR}/${BIN_NAME}"
}

# ──────────────────────────────────────────────
# Configuration
# ──────────────────────────────────────────────
prompt_or_env() {
  local var_name="$1"
  local prompt_text="$2"
  local default_val="${3:-}"
  local current="${!var_name:-}"

  if [ -n "$current" ]; then
    if echo "$var_name" | grep -qi "token"; then
      log_info "${var_name} = [REDACTED]  (from the environment)"
    else
      log_info "${var_name} = ${current}  (from the environment)"
    fi
    return
  fi

  eval "${var_name}=\"${default_val}\""
  if echo "$var_name" | grep -qi "token"; then
    log_info "${var_name} not set"
  else
    log_info "${var_name} = ${default_val:-<none>}  (default)"
  fi
}

# True if the existing config has a real token (older installers wrote "default-token" as a placeholder).
has_node_token() {
  local token
  token="$($SUDO sed -nE 's/^agent_token:[[:space:]]*"?([^"[:space:]]*)"?.*/\1/p' "$CONFIG_FILE" 2>/dev/null | head -n1 || true)"
  [ -n "$token" ] && [ "$token" != "default-token" ]
}

collect_config() {
  echo ""
  echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo -e "${CYAN}  Autohost Agent configuration${NC}"
  echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo ""

  prompt_or_env "AUTOHOST_API_URL"  "API URL (e.g. https://api.autohost.systems)" "https://api.autohost.systems"
  prompt_or_env "AUTOHOST_TOKEN"    "Node token"                                     ""
  prompt_or_env "AUTOHOST_NODE_ID"  "Node ID"                                        "$(hostname)"

  local default_tags=""
  prompt_or_env "AUTOHOST_TAGS"     "Node tags, comma-separated (optional)"   "$default_tags"

  # Derive ws_url and grpc_address from api_url
  local base_url="${AUTOHOST_API_URL}"
  WS_URL="${base_url/https:\/\//wss://}"
  WS_URL="${WS_URL/http:\/\//ws://}"
  WS_URL="${WS_URL%/}/ws"

  # gRPC: same host as the API, port 9090 (enrolling replaces it with the address the server reports)
  local api_host="${base_url#*://}"
  api_host="${api_host%%/*}"
  GRPC_ADDRESS="${AUTOHOST_GRPC_ADDRESS:-${api_host%:*}:9090}"

  echo ""
  log_info "Configuration summary:"
  echo "   api_url:       ${AUTOHOST_API_URL}"
  echo "   ws_url:        ${WS_URL}"
  echo "   grpc_address:  ${GRPC_ADDRESS}"
  echo "   node_id:       ${AUTOHOST_NODE_ID}"
  echo "   tags:          ${AUTOHOST_TAGS:-<none>}"
  echo ""
}

# ──────────────────────────────────────────────
# System user and storage
# ──────────────────────────────────────────────
STORAGE_DIR="/var/lib/autohost"

detect_storage() {
  if [ -n "${AUTOHOST_STORAGE_DIR:-}" ]; then
    STORAGE_DIR="$AUTOHOST_STORAGE_DIR"
    log_info "Using the configured storage directory: ${STORAGE_DIR}"
    return
  fi

  local root_avail_kb
  root_avail_kb=$(df -Pk / | awk 'NR==2 {print $4}')
  local best_mount=""
  local best_avail_kb=0

  while read -r dev fstype mountpoint avail_kb; do
    case "$mountpoint" in
      /|/boot|/boot/*|/snap/*|/run/*|/sys/*|/proc/*|/dev/*|/var/lib/docker/*)
        continue
        ;;
    esac
    case "$fstype" in
      ext4|xfs|btrfs|zfs|f2fs)
        ;;
      *)
        continue
        ;;
    esac
    if [ "${avail_kb:-0}" -gt 33554432 ] && [ "${avail_kb:-0}" -gt "$((root_avail_kb * 2))" ] && [ "${avail_kb:-0}" -gt "$best_avail_kb" ]; then
      best_avail_kb="$avail_kb"
      best_mount="$mountpoint"
    fi
  done < <(df -PTk 2>/dev/null | awk 'NR>1 && $1 ~ /^\/dev\// && $1 !~ /^\/dev\/(loop|zram)/ {print $1, $2, $7, $5}')

  if [ -n "$best_mount" ]; then
    STORAGE_DIR="${best_mount%/}/autohost"
    local best_gb=$((best_avail_kb / 1024 / 1024))
    log_ok "Large secondary disk detected at ${best_mount} (${best_gb} GB free) -> using ${STORAGE_DIR}"
  else
    STORAGE_DIR="/var/lib/autohost"
  fi
}

setup_storage_dirs() {
  detect_storage

  $SUDO mkdir -p "${STORAGE_DIR}/config" \
                 "${STORAGE_DIR}/templates" \
                 "${STORAGE_DIR}/apps" \
                 "${STORAGE_DIR}/logs" \
                 "${STORAGE_DIR}/state" \
                 "${STORAGE_DIR}/backups" \
                 "${STORAGE_DIR}/shared"

  if [ "$STORAGE_DIR" != "/var/lib/autohost" ]; then
    if [ -d "/var/lib/autohost" ] && [ ! -L "/var/lib/autohost" ]; then
      log_info "Moving existing data from /var/lib/autohost to ${STORAGE_DIR}..."
      $SUDO cp -a /var/lib/autohost/. "${STORAGE_DIR}/" 2>/dev/null || true
      $SUDO rm -rf /var/lib/autohost
    fi
    if [ ! -e "/var/lib/autohost" ]; then
      $SUDO ln -s "$STORAGE_DIR" /var/lib/autohost
      log_ok "Symlink created: /var/lib/autohost -> ${STORAGE_DIR}"
    fi
  fi

  $SUDO chown -R "${AGENT_USER}:${AGENT_USER}" "${STORAGE_DIR}" 2>/dev/null || true
  $SUDO chmod 775 "${STORAGE_DIR}/shared" 2>/dev/null || true
  log_ok "Shared folder of the node ready at ${STORAGE_DIR}/shared"
}

create_system_user() {
  if id -u "$AGENT_USER" >/dev/null 2>&1; then
    log_info "System user '${AGENT_USER}' already exists."
  else
    log_info "Creating system user '${AGENT_USER}'..."
    $SUDO useradd \
      --system \
      --no-create-home \
      --shell /bin/bash \
      --comment "Autohost Agent" \
      "$AGENT_USER"
    log_ok "User '${AGENT_USER}' created."
  fi

  # Ensure membership in docker group for container management commands (idempotent)
  if getent group docker >/dev/null 2>&1; then
    $SUDO usermod -aG docker "$AGENT_USER"
    log_ok "User '${AGENT_USER}' added to the docker group."
  fi

  setup_storage_dirs
}

# ──────────────────────────────────────────────
# config.yaml
# ──────────────────────────────────────────────
write_config() {
  log_info "Writing configuration to ${CONFIG_FILE}..."
  $SUDO mkdir -p "$CONFIG_DIR"

  # Build the YAML tags block
  local tags_yaml=""
  if [ -n "${AUTOHOST_TAGS:-}" ]; then
    IFS=',' read -ra tag_arr <<< "$AUTOHOST_TAGS"
    for t in "${tag_arr[@]}"; do
      t="$(echo "$t" | xargs)"  # trim spaces
      tags_yaml="${tags_yaml}  - \"${t}\"\n"
    done
  fi

  $SUDO tee "$CONFIG_FILE" > /dev/null <<EOF
# Autohost Agent — configuration generated by the installer
# Generated: $(date -u +"%Y-%m-%dT%H:%M:%SZ")

api_url:      "${AUTOHOST_API_URL}"
ws_url:       "${WS_URL}"
grpc_address: "${GRPC_ADDRESS}"
agent_token:  "${AUTOHOST_TOKEN}"
node_id:      "${AUTOHOST_NODE_ID}"
storage_dir:  "${STORAGE_DIR}"
shared_dir:   "${STORAGE_DIR}/shared"
tags:
$(printf '%b' "${tags_yaml:-  []\n}")
EOF

  $SUDO chown "root:${AGENT_USER}" "$CONFIG_FILE"
  $SUDO chmod 640 "$CONFIG_FILE"
  log_ok "Configuration written to ${CONFIG_FILE}"
}

# ──────────────────────────────────────────────
# systemd service
# ──────────────────────────────────────────────
install_service() {
  log_info "Installing the systemd service at ${SERVICE_FILE}..."
  $SUDO tee "$SERVICE_FILE" > /dev/null <<EOF
[Unit]
Description=Autohost Monitoring Agent
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${AGENT_USER}
Group=${AGENT_USER}
ExecStart=${BIN_DIR}/${BIN_NAME} ${CONFIG_FILE}
Environment=DOCKER_CONFIG=${STORAGE_DIR}/.docker
Environment=AUTOHOST_STORAGE_DIR=${STORAGE_DIR}
Environment=AUTOHOST_SHARED_DIR=${STORAGE_DIR}/shared
Restart=always
RestartSec=10
StandardOutput=journal
StandardError=journal
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=false
StateDirectory=autohost
ReadWritePaths=-/var/lib/autohost -/media -/mnt -/srv -/opt/autohost

[Install]
WantedBy=multi-user.target
EOF

  $SUDO systemctl daemon-reload
  log_ok "Service installed."
}

# ──────────────────────────────────────────────
# Enable + start
# ──────────────────────────────────────────────
enable_service() {
  $SUDO systemctl enable "$SERVICE_NAME"
  # Without a token the API would reject the agent; enrolling writes one and starts the service.
  if [ "$ENROLLED" != true ]; then
    log_ok "Service '${SERVICE_NAME}' enabled; it starts when the node is enrolled."
    return
  fi
  log_info "Starting ${SERVICE_NAME}..."
  $SUDO systemctl restart "$SERVICE_NAME"
  sleep 2

  if $SUDO systemctl is-active --quiet "$SERVICE_NAME"; then
    log_ok "Service '${SERVICE_NAME}' is running."
  else
    log_warn "The service did not start correctly. Check the logs:"
    echo "   journalctl -u ${SERVICE_NAME} -n 20 --no-pager"
  fi
}

# ──────────────────────────────────────────────
# MAIN
# ──────────────────────────────────────────────
echo ""
echo -e "${CYAN}╔══════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}║      Autohost Agent — Installer              ║${NC}"
echo -e "${CYAN}╚══════════════════════════════════════════════╝${NC}"

require_root

# 1. Download the binary
echo ""
log_info "Step 1/5: Downloading the binary..."
if ! install_from_release; then
  log_warn "Could not download the release. Building from source..."
  install_from_source
fi

# 2. Configuration
echo ""
log_info "Step 2/5: Agent configuration..."
# Reinstalling must not disconnect an enrolled node: keep its configuration unless a token is given.
KEEP_CONFIG=false
ENROLLED=false
if [ -n "${AUTOHOST_TOKEN:-}" ]; then
  ENROLLED=true
elif has_node_token; then
  KEEP_CONFIG=true
  ENROLLED=true
fi
if [ "$KEEP_CONFIG" = true ]; then
  log_info "This node is already enrolled: keeping ${CONFIG_FILE}."
else
  collect_config
fi

# 3. System user
echo ""
log_info "Step 3/5: Creating the system user..."
create_system_user

# 4. Config + service
echo ""
log_info "Step 4/5: Installing the configuration and the service..."
if [ "$KEEP_CONFIG" != true ]; then write_config; fi
install_service

# 5. Enable the service
echo ""
log_info "Step 5/5: Enabling the service..."
enable_service

# ──────────────────────────────────────────────
# Summary
# ──────────────────────────────────────────────
echo ""
echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${GREEN}  ✅ Installation complete${NC}"
echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo ""
echo "  Binary:        ${BIN_DIR}/${BIN_NAME}"
echo "  Configuration: ${CONFIG_FILE}"
echo "  Service:       ${SERVICE_FILE}"
echo ""
echo "  Useful commands:"
echo "    systemctl status ${SERVICE_NAME}"
echo "    journalctl -u ${SERVICE_NAME} -f"
echo "    systemctl restart ${SERVICE_NAME}"
echo ""
if [ "$ENROLLED" != true ]; then
  echo "  Next step: link this node to your panel with the command shown in Connect Node:"
  echo "    autohost enroll link --api ${AUTOHOST_API_URL} --token <token>"
  echo ""
fi
