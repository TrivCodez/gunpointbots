#!/usr/bin/env bash
# ============================================================================
#  GunpointBots Panel — Advanced One-Click Installer v2.0
#  Supports: Ubuntu 20.04+, Debian 11+, RHEL 9+, Rocky Linux 9+, CentOS 9+
# ============================================================================
#  Usage:
#    curl -fsSL https://raw.githubusercontent.com/IamGunpoint/gunpointbots/main/installer.sh | bash
#    bash installer.sh                    # interactive (recommended)
#    bash installer.sh --yes              # non-interactive (uses defaults + env vars)
#    bash installer.sh --resume           # resume a failed/interrupted install
#    bash installer.sh --self-update      # update the installer itself from repo
#
#  Environment variables (override prompts):
#    APP_PORT, DB_NAME, DB_USER, DB_PASS, SESSION_SECRET,
#    ADMIN_USER, ADMIN_PASS, DOMAIN_NAME, SETUP_NGINX, CREATE_ADMIN
# ============================================================================

set -o errexit
set -o pipefail

# ──────────────────────────────────────────────────────────────────────────────
#  CONSTANTS
# ──────────────────────────────────────────────────────────────────────────────

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

REPO_URL="https://github.com/IamGunpoint/gunpointbots.git"
RAW_INSTALLER_URL="https://raw.githubusercontent.com/IamGunpoint/gunpointbots/main/installer.sh"
INSTALL_DIR="/opt/gunpointbots"
SERVICE_NAME="gunpointbots"
STATE_FILE="${INSTALL_DIR}/.install-state"
CONFIG_FILE="${INSTALL_DIR}/.install-config"
LOG_FILE="/var/log/gunpointbots-install.log"
NODE_VERSION="20"
PNPM_VERSION="9"

# Ordered list of all install phases for state tracking
PHASES=(
  "system_deps"
  "nodejs"
  "pnpm"
  "postgresql"
  "database"
  "clone_repo"
  "env_file"
  "npm_deps"
  "db_schema"
  "build_app"
  "admin_user"
  "systemd_service"
  "firewall"
  "nginx"
)

# Flags
NONINTERACTIVE=false
RESUME_MODE=false
SELF_UPDATE=false

# ──────────────────────────────────────────────────────────────────────────────
#  HELPERS
# ──────────────────────────────────────────────────────────────────────────────

log()    { echo -e "${CYAN}[INFO]${NC}  $*" | tee -a "$LOG_FILE"; }
ok()     { echo -e "${GREEN}[OK]${NC}    $*" | tee -a "$LOG_FILE"; }
warn()   { echo -e "${YELLOW}[WARN]${NC}  $*" | tee -a "$LOG_FILE"; }
err()    { echo -e "${RED}[ERR]${NC}   $*" | tee -a "$LOG_FILE"; }
fatal()  { err "$*"; echo -e "${RED}${BOLD}Installation aborted.${NC}" | tee -a "$LOG_FILE"; exit 1; }
ask()    { echo -e "${BOLD}$*${NC}"; }
hint()   { echo -e "${DIM}$*${NC}"; }

# ──────────────────────────────────────────────────────────────────────────────
#  SPINNER — visual feedback for long operations
# ──────────────────────────────────────────────────────────────────────────────

_spin_pid=

spinner_start() {
  local msg="$1"
  [[ -z "$msg" ]] && msg="Working..."
  printf "${CYAN}  ⏳${NC} %s " "$msg"
  bash -c 'while kill -0 $PPID 2>/dev/null; do for s in ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏; do printf "\b%s" "$s"; sleep 0.1; done; done' &
  _spin_pid=$!
  disown 2>/dev/null || true
}

spinner_stop() {
  [[ -n "$_spin_pid" ]] && kill "$_spin_pid" 2>/dev/null || true
  _spin_pid=
  printf "\b %s\n" ""
}

# ──────────────────────────────────────────────────────────────────────────────
#  LOGGING SETUP
# ──────────────────────────────────────────────────────────────────────────────

setup_logging() {
  touch "$LOG_FILE" 2>/dev/null || LOG_FILE="/tmp/gunpointbots-install.log"
  {
    echo "========================================"
    echo "GunpointBots Installer — $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    echo "User: $(whoami) | OS: $(uname -a)"
    echo "========================================"
  } >> "$LOG_FILE"
}

# ──────────────────────────────────────────────────────────────────────────────
#  CLI ARGUMENT PARSING
# ──────────────────────────────────────────────────────────────────────────────

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -y|--yes|--non-interactive)
        NONINTERACTIVE=true ;;
      --resume|--continue)
        RESUME_MODE=true ;;
      --self-update|--update)
        SELF_UPDATE=true ;;
      -h|--help)
        echo -e "${BOLD}GunpointBots Installer v2.0${NC}"
        echo ""
        echo "  Usage: bash installer.sh [OPTIONS]"
        echo ""
        echo "  Options:"
        echo "    -y, --yes             Non-interactive mode (env-var driven)"
        echo "    --resume              Resume a failed/interrupted installation"
        echo "    --self-update         Update the installer from GitHub and exit"
        echo "    -h, --help            Show this help"
        echo ""
        echo "  Env vars (non-interactive mode):"
        echo "    APP_PORT, DB_NAME, DB_USER, DB_PASS, SESSION_SECRET"
        echo "    ADMIN_USER, ADMIN_PASS, DOMAIN_NAME, SETUP_NGINX, CREATE_ADMIN"
        echo ""
        exit 0 ;;
      *)
        echo -e "${YELLOW}Unknown option: $1${NC}"
        echo "Usage: bash installer.sh [--yes] [--resume] [--self-update]"
        exit 1 ;;
    esac
    shift
  done
}

# ──────────────────────────────────────────────────────────────────────────────
#  SELF-UPDATE
# ──────────────────────────────────────────────────────────────────────────────

self_update() {
  log "Checking for installer updates..."
  local tmpfile
  tmpfile=$(mktemp)
  if curl -fsSL "$RAW_INSTALLER_URL" -o "$tmpfile"; then
    if ! diff -q "$tmpfile" "$0" &>/dev/null; then
      log "New installer version found. Updating..."
      cat "$tmpfile" > "$0"
      chmod +x "$0"
      ok "Installer updated to latest version."
      rm -f "$tmpfile"
      hint "Rerun installer with: bash $0"
      exit 0
    fi
    rm -f "$tmpfile"
    ok "Installer is already up to date."
  else
    warn "Could not fetch latest installer. Continuing with current version."
    rm -f "$tmpfile"
  fi
}

# ──────────────────────────────────────────────────────────────────────────────
#  AUTO-SUDO
# ──────────────────────────────────────────────────────────────────────────────

auto_sudo() {
  if [[ $EUID -ne 0 ]]; then
    if command -v sudo &>/dev/null; then
      echo -e "${YELLOW}⚠ Not running as root. Re-executing with sudo...${NC}"
      exec sudo bash "$0" "$@"
    else
      fatal "sudo is required. Please run: sudo bash installer.sh"
    fi
  fi
}

# ──────────────────────────────────────────────────────────────────────────────
#  OS DETECTION
# ──────────────────────────────────────────────────────────────────────────────

detect_os() {
  if [[ -f /etc/os-release ]]; then
    . /etc/os-release
    OS=$ID
    OS_VERSION=$VERSION_ID
    OS_LIKE=${ID_LIKE,,}
  else
    fatal "Cannot detect OS. Only Ubuntu/Debian/RHEL derivatives are supported."
  fi

  case "$OS" in
    ubuntu|debian|pop|linuxmint|elementary|zorin)
      PKG_MANAGER="apt-get"
      PKG_INSTALL="apt-get install -y -qq"
      PKG_UPDATE="apt-get update -qq"
      ;;
    rhel|rocky|centos|almalinux|fedora)
      PKG_MANAGER="dnf"
      PKG_INSTALL="dnf install -y -q"
      PKG_UPDATE="dnf check-update -q || true"
      if ! command -v dnf &>/dev/null; then
        PKG_MANAGER="yum"
        PKG_INSTALL="yum install -y -q"
        PKG_UPDATE="yum check-update -q || true"
      fi
      ;;
    *)
      if echo "$OS_LIKE" | grep -qE 'debian|ubuntu'; then
        PKG_MANAGER="apt-get"
        PKG_INSTALL="apt-get install -y -qq"
        PKG_UPDATE="apt-get update -qq"
      elif echo "$OS_LIKE" | grep -qE 'rhel|fedora|centos'; then
        PKG_MANAGER="dnf"
        PKG_INSTALL="dnf install -y -q"
        PKG_UPDATE="dnf check-update -q || true"
      else
        fatal "Unsupported OS: $OS ($OS_LIKE). Please use Ubuntu 20.04+, Debian 11+, or RHEL 9+."
      fi
      ;;
  esac

  log "Detected OS: ${OS} ${OS_VERSION} (pkg: ${PKG_MANAGER})"
}

# ──────────────────────────────────────────────────────────────────────────────
#  STATE MANAGEMENT
# ──────────────────────────────────────────────────────────────────────────────

init_state() {
  mkdir -p "$INSTALL_DIR"
  touch "$STATE_FILE"
}

phase_completed() {
  local phase="$1"
  grep -qx "${phase}" "$STATE_FILE" 2>/dev/null
}

mark_completed() {
  local phase="$1"
  if ! phase_completed "$phase"; then
    echo "$phase" >> "$STATE_FILE"
  fi
}

save_config() {
  cat > "$CONFIG_FILE" <<'CONFEOF'
# GunpointBots Installer Config — saved $(date -u '+%Y-%m-%dT%H:%M:%SZ')
CONFEOF
  {
    echo "APP_PORT='${APP_PORT}'"
    echo "DB_NAME='${DB_NAME}'"
    echo "DB_USER='${DB_USER}'"
    echo "DB_PASS='${DB_PASS}'"
    echo "SESSION_SECRET='${SESSION_SECRET}'"
    echo "CREATE_ADMIN='${CREATE_ADMIN}'"
    echo "ADMIN_USER='${ADMIN_USER}'"
    echo "ADMIN_PASS='${ADMIN_PASS}'"
    echo "SETUP_NGINX='${SETUP_NGINX}'"
    echo "DOMAIN_NAME='${DOMAIN_NAME}'"
    echo "DATABASE_URL='${DATABASE_URL}'"
  } >> "$CONFIG_FILE"
  chmod 600 "$CONFIG_FILE"
}

load_config() {
  if [[ -f "$CONFIG_FILE" ]]; then
    log "Loading saved configuration from $CONFIG_FILE"
    source "$CONFIG_FILE"
    DATABASE_URL="postgresql://$DB_USER:$DB_PASS@localhost:5432/$DB_NAME"
    return 0
  fi
  return 1
}

# ──────────────────────────────────────────────────────────────────────────────
#  BANNER
# ──────────────────────────────────────────────────────────────────────────────

print_banner() {
  echo ""
  echo -e "${CYAN}${BOLD}"
  echo "  ██████╗ ██╗   ██╗███╗   ██╗██████╗  ██████╗ ██╗███╗   ██╗████████╗"
  echo "  ██╔════╝ ██║   ██║████╗  ██║██╔══██╗██╔═══██╗██║████╗  ██║╚══██╔══╝"
  echo "  ██║  ███╗██║   ██║██╔██╗ ██║██████╔╝██║   ██║██║██╔██╗ ██║   ██║"
  echo "  ██║   ██║██║   ██║██║╚██╗██║██╔═══╝ ██║   ██║██║██║╚██╗██║   ██║"
  echo "  ╚██████╔╝╚██████╔╝██║ ╚████║██║     ╚██████╔╝██║██║ ╚████║   ██║"
  echo "   ╚═════╝  ╚═════╝ ╚═╝  ╚═══╝╚═╝      ╚═════╝ ╚═╝╚═╝  ╚═══╝   ╚═╝"
  echo -e "${NC}"
  echo -e "${BOLD}         Bot Hosting Panel — Advanced Installer v2.0${NC}"
  echo ""
  echo -e "  ${CYAN}├─${NC} Auto-sudo      ${CYAN}├─${NC} Resume support   ${CYAN}├─${NC} State persistence"
  echo -e "  ${CYAN}├─${NC} Multi-OS        ${CYAN}├─${NC} Non-interactive  ${CYAN}├─${NC} Progress tracking"
  echo ""
}

# ──────────────────────────────────────────────────────────────────────────────
#  PACKAGE CHECK — individually verify each system package
# ──────────────────────────────────────────────────────────────────────────────

_missing_pkgs=()

check_system_pkg() {
  local pkg="$1"
  if command -v dpkg &>/dev/null; then
    if ! dpkg -s "$pkg" &>/dev/null; then
      _missing_pkgs+=("$pkg")
    fi
  elif command -v rpm &>/dev/null; then
    if ! rpm -q "$pkg" &>/dev/null; then
      _missing_pkgs+=("$pkg")
    fi
  else
    # Fallback: try which for binaries
    if ! command -v "$pkg" &>/dev/null 2>&1; then
      _missing_pkgs+=("$pkg")
    fi
  fi
}

install_missing_packages() {
  local pkgs=("$@")
  _missing_pkgs=()

  for pkg in "${pkgs[@]}"; do
    check_system_pkg "$pkg"
  done

  if [[ ${#_missing_pkgs[@]} -eq 0 ]]; then
    return 0
  fi

  log "Installing missing packages: ${_missing_pkgs[*]}"
  spinner_start "Installing system packages..."
  # Update package lists first
  $PKG_UPDATE 2>&1 | tee -a "$LOG_FILE" | tail -1 || true
  $PKG_INSTALL "${_missing_pkgs[@]}" 2>&1 | tee -a "$LOG_FILE" | tail -1 || {
    spinner_stop
    fatal "Failed to install packages: ${_missing_pkgs[*]}"
  }
  spinner_stop
  ok "Packages installed: ${_missing_pkgs[*]}"
}

# ──────────────────────────────────────────────────────────────────────────────
#  CONFIGURATION COLLECTION
# ──────────────────────────────────────────────────────────────────────────────

read_with_default() {
  local var_name="$1" prompt="$2" default_val="$3"
  local val
  ask "  ${prompt} [default: ${default_val}]:"
  read -r val
  val="${val:-${default_val}}"
  eval "$var_name='$val'"
}

read_secret() {
  local var_name="$1" prompt="$2" min_len="${3:-1}"
  while true; do
    ask "  ${prompt}:"
    read -rs val
    echo ""
    if [[ ${#val} -lt $min_len ]]; then
      warn "Must be at least ${min_len} character(s). Try again."
    else
      eval "$var_name='$val'"
      break
    fi
  done
}

collect_config() {
  local has_saved=false
  if $RESUME_MODE || $NONINTERACTIVE; then
    if load_config; then
      has_saved=true
    fi
  fi

  # If in resume mode and config loaded, skip prompting entirely
  if $RESUME_MODE && $has_saved; then
    log "Resuming with saved config."
    return
  fi

  # If non-interactive, use env vars or defaults
  if $NONINTERACTIVE; then
    APP_PORT="${APP_PORT:-8080}"
    DB_NAME="${DB_NAME:-gunpointbots}"
    DB_USER="${DB_USER:-gbpanel}"
    DB_PASS="${DB_PASS:?Non-interactive mode requires DB_PASS env var}"
    SESSION_SECRET="${SESSION_SECRET:-$(openssl rand -hex 32)}"
    CREATE_ADMIN="${CREATE_ADMIN:-y}"
    ADMIN_USER="${ADMIN_USER:-admin}"
    ADMIN_PASS="${ADMIN_PASS:-}"
    SETUP_NGINX="${SETUP_NGINX:-n}"
    DOMAIN_NAME="${DOMAIN_NAME:-}"
    return
  fi

  # Interactive mode
  echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo -e "${BOLD}  Configuration${NC}"
  echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo ""

  read_with_default "APP_PORT" "Panel port" "8080"
  read_with_default "DB_NAME" "PostgreSQL database name" "gunpointbots"
  read_with_default "DB_USER" "PostgreSQL user" "gbpanel"
  read_secret "DB_PASS" "PostgreSQL password (required, no spaces)" 1

  ask "  JWT session secret [leave blank to auto-generate]:"
  read -r INPUT_SECRET
  SESSION_SECRET="${INPUT_SECRET:-$(openssl rand -hex 32)}"
  [[ -z "$INPUT_SECRET" ]] && info "Auto-generated session secret."

  echo ""
  ask "  Create admin account? [Y/n]:"
  read -r CREATE_ADMIN
  CREATE_ADMIN="${CREATE_ADMIN:-Y}"

  if [[ "$CREATE_ADMIN" =~ ^[Yy]$ ]]; then
    read_with_default "ADMIN_USER" "Admin username" "admin"
    read_secret "ADMIN_PASS" "Admin password (min 8 chars)" 8
  fi

  echo ""
  ask "  Set up Nginx reverse proxy? [y/N]:"
  read -r SETUP_NGINX
  SETUP_NGINX="${SETUP_NGINX:-N}"

  if [[ "$SETUP_NGINX" =~ ^[Yy]$ ]]; then
    ask "  Domain name (e.g. panel.yourdomain.com):"
    read -r DOMAIN_NAME
    if [[ -z "$DOMAIN_NAME" ]]; then
      warn "No domain provided. Skipping nginx setup."
      SETUP_NGINX="N"
    fi
  fi

  # Summary
  echo ""
  echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo -e "  Port:        ${CYAN}${APP_PORT}${NC}"
  echo -e "  DB Name:     ${CYAN}${DB_NAME}${NC}"
  echo -e "  DB User:     ${CYAN}${DB_USER}${NC}"
  echo -e "  Admin user:  ${CYAN}${ADMIN_USER:-(skipped)}${NC}"
  echo -e "  Nginx:       ${CYAN}${SETUP_NGINX}${NC}"
  [[ "$SETUP_NGINX" =~ ^[Yy]$ ]] && echo -e "  Domain:      ${CYAN}${DOMAIN_NAME}${NC}"
  echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo ""

  ask "  Looks good? Start installation? [Y/n]:"
  read -r CONFIRM
  CONFIRM="${CONFIRM:-Y}"
  if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 0
  fi
}

# ──────────────────────────────────────────────────────────────────────────────
#  INSTALLATION PHASES
# ──────────────────────────────────────────────────────────────────────────────

# --- Phase 1: System dependencies ---

install_system_deps() {
  phase_completed "system_deps" && { log "Skipping: system deps already installed"; return 0; }

  local common_pkgs
  case "$PKG_MANAGER" in
    apt-get)
      common_pkgs=(
        curl wget git build-essential ca-certificates gnupg lsb-release
        openssl procps psmisc unzip software-properties-common
        python3 python3-pip
      )
      ;;
    dnf|yum)
      common_pkgs=(
        curl wget git gcc gcc-c++ make ca-certificates gnupg
        openssl procps-ng psmisc unzip
        python3 python3-pip
      )
      ;;
  esac

  install_missing_packages "${common_pkgs[@]}"
  mark_completed "system_deps"
}

# --- Phase 2: Node.js ---

install_node() {
  phase_completed "nodejs" && { log "Skipping: Node.js already set up"; return 0; }

  if command -v node &>/dev/null; then
    local major
    major=$(node --version | grep -oP 'v?\K\d+' | head -1)
    if [[ "$major" -ge "$NODE_VERSION" ]]; then
      ok "Node.js v$(node --version) already installed."
      mark_completed "nodejs"
      return 0
    fi
    warn "Node.js v${major} is too old (need ${NODE_VERSION}+). Upgrading..."
  fi

  log "Installing Node.js ${NODE_VERSION}..."
  spinner_start "Installing Node.js..."

  case "$PKG_MANAGER" in
    apt-get)
      curl -fsSL "https://deb.nodesource.com/setup_${NODE_VERSION}.x" | bash - 2>&1 | tee -a "$LOG_FILE" | tail -1
      $PKG_INSTALL nodejs 2>&1 | tee -a "$LOG_FILE" | tail -1
      ;;
    dnf|yum)
      curl -fsSL "https://rpm.nodesource.com/setup_${NODE_VERSION}.x" | bash - 2>&1 | tee -a "$LOG_FILE" | tail -1
      $PKG_INSTALL nodejs 2>&1 | tee -a "$LOG_FILE" | tail -1
      ;;
  esac

  spinner_stop
  command -v node &>/dev/null || fatal "Node.js installation failed."
  ok "Node.js $(node --version) installed."
  mark_completed "nodejs"
}

# --- Phase 3: pnpm ---

install_pnpm() {
  phase_completed "pnpm" && { log "Skipping: pnpm already set up"; return 0; }

  if command -v pnpm &>/dev/null; then
    ok "pnpm $(pnpm --version) already installed."
    mark_completed "pnpm"
    return 0
  fi

  log "Installing pnpm..."
  spinner_start "Installing pnpm..."
  npm install -g "pnpm@${PNPM_VERSION}" --quiet 2>&1 | tee -a "$LOG_FILE" | tail -1
  spinner_stop

  command -v pnpm &>/dev/null || fatal "pnpm installation failed."
  ok "pnpm $(pnpm --version) installed."
  mark_completed "pnpm"
}

# --- Phase 4: PostgreSQL ---

install_postgres() {
  phase_completed "postgresql" && { log "Skipping: PostgreSQL already set up"; return 0; }

  if command -v psql &>/dev/null; then
    ok "PostgreSQL already installed."
  else
    log "Installing PostgreSQL..."
    spinner_start "Installing PostgreSQL..."

    case "$PKG_MANAGER" in
      apt-get)
        $PKG_INSTALL postgresql postgresql-contrib 2>&1 | tee -a "$LOG_FILE" | tail -1
        ;;
      dnf|yum)
        $PKG_INSTALL postgresql-server postgresql-contrib 2>&1 | tee -a "$LOG_FILE" | tail -1
        if ! command -v psql &>/dev/null; then
          $PKG_INSTALL postgresql 2>&1 | tee -a "$LOG_FILE" | tail -1
        fi
        ;;
    esac

    spinner_stop
    command -v psql &>/dev/null || fatal "PostgreSQL installation failed."

    # Initialize DB on RHEL-family if needed
    if [[ ! -d /var/lib/pgsql/data ]]; then
      postgresql-setup --initdb 2>/dev/null || true
    fi

    # Enable and start
    systemctl enable postgresql --quiet 2>/dev/null || true
    systemctl start postgresql 2>/dev/null || true
    ok "PostgreSQL installed and started."
  fi

  # Ensure service is running
  if ! systemctl is-active --quiet postgresql 2>/dev/null; then
    log "Starting PostgreSQL service..."
    systemctl start postgresql 2>/dev/null || true
  fi

  mark_completed "postgresql"
}

# --- Phase 5: Database ---

setup_database() {
  phase_completed "database" && { log "Skipping: database already configured"; return 0; }

  log "Configuring PostgreSQL database..."

  # Create user if not exists
  if sudo -u postgres psql -tAc "SELECT 1 FROM pg_roles WHERE rolname='$DB_USER'" 2>/dev/null | grep -q 1; then
    warn "DB user '$DB_USER' already exists."
  else
    sudo -u postgres psql -c "CREATE USER $DB_USER WITH PASSWORD '$DB_PASS';" 2>&1 | tee -a "$LOG_FILE"
    ok "DB user '$DB_USER' created."
  fi

  # Create database if not exists
  if sudo -u postgres psql -lqt 2>/dev/null | cut -d \| -f 1 | grep -qw "$DB_NAME"; then
    warn "Database '$DB_NAME' already exists."
  else
    sudo -u postgres psql -c "CREATE DATABASE $DB_NAME OWNER $DB_USER;" 2>&1 | tee -a "$LOG_FILE"
    ok "Database '$DB_NAME' created."
  fi

  # Grant privileges
  sudo -u postgres psql -c "GRANT ALL PRIVILEGES ON DATABASE $DB_NAME TO $DB_USER;" 2>/dev/null
  sudo -u postgres psql -d "$DB_NAME" -c "GRANT ALL ON SCHEMA public TO $DB_USER;" 2>/dev/null

  DATABASE_URL="postgresql://$DB_USER:$DB_PASS@localhost:5432/$DB_NAME"
  ok "Database ready."
  save_config
  mark_completed "database"
}

# --- Phase 6: Clone repo ---

clone_repo() {
  phase_completed "clone_repo" && { log "Skipping: repo already cloned"; return 0; }

  if [[ -d "$INSTALL_DIR/.git" ]]; then
    log "Repository exists. Pulling latest changes..."
    cd "$INSTALL_DIR"
    git pull origin main 2>&1 | tee -a "$LOG_FILE" | tail -3 || warn "Could not pull latest."
  else
    log "Cloning GunpointBots from GitHub..."
    spinner_start "Cloning repository..."
    git clone "$REPO_URL" "$INSTALL_DIR" 2>&1 | tee -a "$LOG_FILE" | tail -3
    spinner_stop
    [[ -d "$INSTALL_DIR/.git" ]] || fatal "Failed to clone repository."
  fi

  ok "Repository ready at ${INSTALL_DIR}."
  mark_completed "clone_repo"
}

# --- Phase 7: Environment file ---

write_env() {
  phase_completed "env_file" && { log "Skipping: .env already written"; return 0; }

  cat > "$INSTALL_DIR/.env" <<EOF
DATABASE_URL=$DATABASE_URL
SESSION_SECRET=$SESSION_SECRET
PORT=$APP_PORT
NODE_ENV=production
EOF
  chmod 600 "$INSTALL_DIR/.env"
  ok ".env file written."
  mark_completed "env_file"
}

# --- Phase 8: npm dependencies ---

install_deps() {
  phase_completed "npm_deps" && { log "Skipping: npm deps already installed"; return 0; }

  log "Installing npm dependencies (this may take a minute)..."
  cd "$INSTALL_DIR"

  export PNPM_HOME="/root/.local/share/pnpm"
  export PATH="$PNPM_HOME:$PATH"

  spinner_start "Installing npm dependencies..."
  if pnpm install --frozen-lockfile 2>&1 | tee -a "$LOG_FILE" | tail -5; then
    :
  else
    log "Frozen-lockfile failed, trying without..."
    pnpm install --no-frozen-lockfile 2>&1 | tee -a "$LOG_FILE" | tail -5
  fi
  spinner_stop

  ok "Dependencies installed."
  mark_completed "npm_deps"
}

# --- Phase 9: Database schema ---

push_schema() {
  phase_completed "db_schema" && { log "Skipping: DB schema already pushed"; return 0; }

  log "Pushing database schema..."
  cd "$INSTALL_DIR"
  export DATABASE_URL

  spinner_start "Pushing database schema..."
  pnpm --filter @workspace/db run push 2>&1 | tee -a "$LOG_FILE" | tail -5
  local ret=$?
  spinner_stop

  [[ $ret -eq 0 ]] || fatal "Database schema push failed. Check DATABASE_URL and PostgreSQL."
  ok "Database schema ready."
  mark_completed "db_schema"
}

# --- Phase 10: Build ---

build_app() {
  phase_completed "build_app" && { log "Skipping: app already built"; return 0; }

  log "Building the panel..."
  cd "$INSTALL_DIR"

  spinner_start "Building application..."
  pnpm --filter @workspace/api-server run build 2>&1 | tee -a "$LOG_FILE" | tail -10
  local ret=$?
  spinner_stop

  [[ $ret -eq 0 ]] || fatal "Build failed. Check logs above for TypeScript errors."
  ok "Build complete."
  mark_completed "build_app"
}

# --- Phase 11: Admin user ---

get_python_bcrypt() {
  if python3 -c "import bcrypt" &>/dev/null; then
    return 0
  fi
  # Install python3-bcrypt via system or pip
  if command -v "$PKG_MANAGER" &>/dev/null; then
    $PKG_INSTALL python3-bcrypt 2>/dev/null || true
  fi
  if python3 -c "import bcrypt" &>/dev/null; then
    return 0
  fi
  pip3 install bcrypt --quiet 2>/dev/null || python3 -m pip install bcrypt --quiet 2>/dev/null
  python3 -c "import bcrypt" &>/dev/null
}

create_admin() {
  phase_completed "admin_user" && { log "Skipping: admin user already created"; return 0; }

  if [[ ! "$CREATE_ADMIN" =~ ^[Yy]$ ]]; then
    mark_completed "admin_user"
    return 0
  fi

  log "Creating admin account '${ADMIN_USER}'..."

  get_python_bcrypt || fatal "Could not install bcrypt for password hashing."

  # Generate bcrypt hash via Python
  local ADMIN_HASH
  ADMIN_HASH=$(python3 <<PYEOF 2>/dev/null
import bcrypt, sys
pw = b"""${ADMIN_PASS}"""
if len(pw) == 0:
    sys.exit(1)
print(bcrypt.hashpw(pw, bcrypt.gensalt(12)).decode())
PYEOF
) || {
    warn "Password hash generation failed. Skipping admin creation."
    mark_completed "admin_user"
    return 0
  }

  if [[ -z "$ADMIN_HASH" ]]; then
    warn "Could not generate password hash. Skipping admin creation."
    mark_completed "admin_user"
    return 0
  fi

  # Escape single quotes in values for SQL
  local safe_user
  safe_user=$(echo "$ADMIN_USER" | sed "s/'/''/g")
  local safe_hash
  safe_hash=$(echo "$ADMIN_HASH" | sed "s/'/''/g")

  sudo -u postgres psql -d "$DB_NAME" -c "
    INSERT INTO users (username, password_hash, role, is_suspended, force_password_change, theme, language)
    VALUES ('${safe_user}', '${safe_hash}', 'admin', false, false, 'dark', 'en')
    ON CONFLICT (username)
    DO UPDATE SET password_hash = EXCLUDED.password_hash, role = 'admin';
  " 2>&1 | tee -a "$LOG_FILE" && ok "Admin account '${ADMIN_USER}' ready." || \
    warn "Could not insert admin user. Create manually after panel starts."

  mark_completed "admin_user"
}

# --- Phase 12: systemd service ---

setup_service() {
  phase_completed "systemd_service" && { log "Skipping: systemd service already configured"; return 0; }

  log "Setting up systemd service..."

  cat > "/etc/systemd/system/${SERVICE_NAME}.service" <<EOF
[Unit]
Description=GunpointBots Panel
After=network.target postgresql.service
Wants=postgresql.service

[Service]
Type=simple
WorkingDirectory=${INSTALL_DIR}/artifacts/api-server
ExecStart=/usr/bin/node --enable-source-maps ${INSTALL_DIR}/artifacts/api-server/dist/index.mjs
Restart=always
RestartSec=5
Environment=NODE_ENV=production
Environment=PORT=${APP_PORT}
EnvironmentFile=${INSTALL_DIR}/.env
StandardOutput=journal
StandardError=journal
SyslogIdentifier=${SERVICE_NAME}

# Security hardening
NoNewPrivileges=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable "$SERVICE_NAME" --quiet

  spinner_start "Starting service..."
  systemctl restart "$SERVICE_NAME"
  sleep 3
  spinner_stop

  if systemctl is-active --quiet "$SERVICE_NAME"; then
    ok "Service '${SERVICE_NAME}' is running."
  else
    warn "Service may have failed to start. Check: journalctl -u ${SERVICE_NAME} -n 30"
  fi

  mark_completed "systemd_service"
}

# --- Phase 13: Firewall ---

open_firewall() {
  phase_completed "firewall" && { log "Skipping: firewall already configured"; return 0; }

  if command -v ufw &>/dev/null && ufw status | grep -q "Status: active"; then
    log "Opening firewall port ${APP_PORT}..."
    ufw allow "${APP_PORT}/tcp" --quiet 2>/dev/null || true
    if [[ "$SETUP_NGINX" =~ ^[Yy]$ ]]; then
      ufw allow "Nginx Full" --quiet 2>/dev/null || true
    fi
    ok "Firewall updated."
  elif command -v firewall-cmd &>/dev/null && systemctl is-active --quiet firewalld; then
    log "Opening firewall port ${APP_PORT} via firewalld..."
    firewall-cmd --add-port="${APP_PORT}/tcp" --permanent 2>/dev/null || true
    if [[ "$SETUP_NGINX" =~ ^[Yy]$ ]]; then
      firewall-cmd --add-service=http --permanent 2>/dev/null || true
      firewall-cmd --add-service=https --permanent 2>/dev/null || true
    fi
    firewall-cmd --reload 2>/dev/null || true
    ok "Firewall updated (firewalld)."
  else
    log "No active firewall detected; skipping."
  fi

  mark_completed "firewall"
}

# --- Phase 14: Nginx ---

setup_nginx() {
  phase_completed "nginx" && { log "Skipping: Nginx already configured"; return 0; }

  if [[ ! "$SETUP_NGINX" =~ ^[Yy]$ ]]; then
    mark_completed "nginx"
    return 0
  fi

  log "Setting up Nginx reverse proxy..."
  install_missing_packages "nginx"

  # Ensure nginx is started
  systemctl enable nginx --quiet 2>/dev/null || true
  systemctl start nginx 2>/dev/null || true

  cat > "/etc/nginx/sites-available/${SERVICE_NAME}" <<EOF
server {
    listen 80;
    server_name ${DOMAIN_NAME};

    client_max_body_size 100M;

    location / {
        proxy_pass http://127.0.0.1:${APP_PORT};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_cache_bypass \$http_upgrade;
        proxy_read_timeout 300s;
        proxy_connect_timeout 75s;
    }
}
EOF

  # Enable site (handle debian vs rhel paths)
  if [[ -d /etc/nginx/sites-enabled ]]; then
    ln -sf "/etc/nginx/sites-available/${SERVICE_NAME}" "/etc/nginx/sites-enabled/"
    # Remove default if it exists
    rm -f /etc/nginx/sites-enabled/default 2>/dev/null || true
  elif [[ -d /etc/nginx/conf.d ]]; then
    cp "/etc/nginx/sites-available/${SERVICE_NAME}" "/etc/nginx/conf.d/${SERVICE_NAME}.conf"
  fi

  nginx -t 2>&1 | tee -a "$LOG_FILE" && systemctl reload nginx
  ok "Nginx configured for ${DOMAIN_NAME} → localhost:${APP_PORT}"

  # Let's Encrypt SSL
  if $NONINTERACTIVE; then
    SETUP_SSL="${SETUP_SSL:-N}"
  else
    echo ""
    ask "  Install SSL certificate with Let's Encrypt? [y/N]:"
    read -r SETUP_SSL
    SETUP_SSL="${SETUP_SSL:-N}"
  fi

  if [[ "$SETUP_SSL" =~ ^[Yy]$ ]]; then
    install_missing_packages "certbot" "python3-certbot-nginx"
    spinner_start "Obtaining SSL certificate..."
    certbot --nginx -d "$DOMAIN_NAME" --non-interactive --agree-tos \
      --register-unsafely-without-email 2>&1 | tee -a "$LOG_FILE" | tail -5
    spinner_stop
    ok "SSL certificate installed for ${DOMAIN_NAME}"
  fi

  mark_completed "nginx"
}

# ──────────────────────────────────────────────────────────────────────────────
#  SUMMARY
# ──────────────────────────────────────────────────────────────────────────────

print_summary() {
  # Get server IP
  local SERVER_IP
  SERVER_IP=$(curl -s --connect-timeout 5 ifconfig.me 2>/dev/null || hostname -I 2>/dev/null | awk '{print $1}' || echo "<your-server-ip>")

  echo ""
  echo -e "${GREEN}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo -e "${GREEN}${BOLD}  ✓ GunpointBots Panel installed successfully!${NC}"
  echo -e "${GREEN}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo ""

  if [[ "$SETUP_NGINX" =~ ^[Yy]$ ]]; then
    echo -e "  ${BOLD}Panel URL:${NC}   http://${DOMAIN_NAME}"
  else
    echo -e "  ${BOLD}Panel URL:${NC}   http://${SERVER_IP}:${APP_PORT}"
  fi

  echo -e "  ${BOLD}API Base:${NC}    http://${SERVER_IP}:${APP_PORT}/api"
  echo -e "  ${BOLD}Health:${NC}      http://${SERVER_IP}:${APP_PORT}/api/healthz"
  echo ""

  if [[ "$CREATE_ADMIN" =~ ^[Yy]$ ]]; then
    echo -e "  ${BOLD}Admin user:${NC}  ${ADMIN_USER}"
    echo -e "  ${BOLD}Admin pass:${NC}  (what you entered)"
  fi

  echo ""
  echo -e "  ${BOLD}Useful commands:${NC}"
  echo -e "  ${CYAN}systemctl status ${SERVICE_NAME}${NC}           — check status"
  echo -e "  ${CYAN}systemctl restart ${SERVICE_NAME}${NC}          — restart panel"
  echo -e "  ${CYAN}journalctl -u ${SERVICE_NAME} -f${NC}           — live logs"
  echo -e "  ${CYAN}systemctl stop ${SERVICE_NAME}${NC}             — stop panel"
  echo -e "  ${CYAN}bash ${INSTALL_DIR}/installer.sh --resume${NC}   — re-run to fix issues"
  echo ""
  echo -e "  ${BOLD}Install dir:${NC}  ${INSTALL_DIR}"
  echo -e "  ${BOLD}Env file:${NC}     ${INSTALL_DIR}/.env"
  echo -e "  ${BOLD}Log file:${NC}     ${LOG_FILE}"
  echo ""
  echo -e "  ${DIM}Pro tip: Run 'bash installer.sh --self-update' to update the installer.${NC}"
  echo -e "${GREEN}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo ""
}

# ──────────────────────────────────────────────────────────────────────────────
#  ROLLBACK — clean up on critical failure
# ──────────────────────────────────────────────────────────────────────────────

rollback() {
  local failed_phase="$1"
  echo ""
  echo -e "${YELLOW}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo -e "${YELLOW}${BOLD}  ⚠ Installation failed at phase: ${failed_phase}${NC}"
  echo -e "${YELLOW}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo ""
  echo -e "  Check the log file for details: ${CYAN}${LOG_FILE}${NC}"
  echo ""
  echo -e "  To resume from where you left off:"
  echo -e "    ${CYAN}bash installer.sh --resume${NC}"
  echo ""

  # Only roll back critical phases
  case "$failed_phase" in
    systemd_service|nginx)
      warn "Stopping partially-configured services..."
      systemctl stop "$SERVICE_NAME" 2>/dev/null || true
      ;;
  esac

  exit 1
}

# ──────────────────────────────────────────────────────────────────────────────
#  CLEAN STATE (for full re-installs)
# ──────────────────────────────────────────────────────────────────────────────

reset_state() {
  rm -f "$STATE_FILE"
  log "Installation state reset. Will perform full install."
}

# ──────────────────────────────────────────────────────────────────────────────
#  MAIN
# ──────────────────────────────────────────────────────────────────────────────

main() {
  setup_logging
  parse_args "$@"

  # Self-update if requested
  $SELF_UPDATE && { self_update; exit 0; }

  # Auto-sudo
  auto_sudo "$@"

  print_banner
  detect_os
  init_state

  # In resume mode, load saved config; for fresh install, collect new config
  if $RESUME_MODE; then
    if [[ ! -f "$STATE_FILE" ]] || [[ ! -s "$STATE_FILE" ]]; then
      warn "No saved state found. Starting fresh installation."
      RESUME_MODE=false
      collect_config
    else
      collect_config  # tries to load saved config
      log "Resuming installation from saved state..."
    fi
  else
    collect_config
    # Fresh start — reset state so all phases run
    reset_state
  fi

  echo ""
  log "Starting installation..."
  echo ""

  # Run each phase with error trapping
  declare -A PHASE_FUNCTIONS=(
    ["system_deps"]="install_system_deps"
    ["nodejs"]="install_node"
    ["pnpm"]="install_pnpm"
    ["postgresql"]="install_postgres"
    ["database"]="setup_database"
    ["clone_repo"]="clone_repo"
    ["env_file"]="write_env"
    ["npm_deps"]="install_deps"
    ["db_schema"]="push_schema"
    ["build_app"]="build_app"
    ["admin_user"]="create_admin"
    ["systemd_service"]="setup_service"
    ["firewall"]="open_firewall"
    ["nginx"]="setup_nginx"
  )

  local total=${#PHASES[@]}
  local current=0

  for phase in "${PHASES[@]}"; do
    current=$((current + 1))
    local func="${PHASE_FUNCTIONS[$phase]}"

    if phase_completed "$phase"; then
      echo -e "  ${DIM}[${current}/${total}] ${phase} — already completed ✓${NC}"
      continue
    fi

    echo -e "  ${BOLD}[${current}/${total}]${NC} ${phase}..."
    (
      if ! $func 2>&1; then
        echo "PHASE_FAILED=${phase}" >&2
        exit 1
      fi
    ) || {
      local exit_code=$?
      if [[ $exit_code -eq 1 ]] && grep -q "PHASE_FAILED=${phase}" <<< "$(cat /proc/self/fd/2 2>/dev/null || echo '')" 2>/dev/null; then
        rollback "$phase"
      fi
      rollback "$phase"
    }

    echo ""
  done

  save_config
  print_summary
}

main "$@"
