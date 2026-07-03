#!/usr/bin/env bash
# installDockerOnLinuxLTS.sh
# Detects the Linux distro, verifies it's a supported LTS release, shows what
# will be installed, asks for confirmation, then installs Docker Engine from
# Docker's official repositories.
#
# Usage: sudo bash installDockerOnLinuxLTS.sh

set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

info()  { echo -e "${CYAN}==>${NC} $1"; }
warn()  { echo -e "${YELLOW}!!${NC} $1"; }
error() { echo -e "${RED}ERROR:${NC} $1" >&2; }

# ---------------------------------------------------------------------------
# 0. Must be root
# ---------------------------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then
  error "Run this as root (use: sudo bash $0)"
  exit 1
fi

# ---------------------------------------------------------------------------
# 1. Detect OS
# ---------------------------------------------------------------------------
if [ ! -f /etc/os-release ]; then
  error "Cannot detect OS: /etc/os-release not found."
  exit 1
fi
. /etc/os-release

DISTRO_ID="${ID:-}"
DISTRO_VERSION="${VERSION_ID:-}"
DISTRO_CODENAME="${VERSION_CODENAME:-}"
DISTRO_NAME="${PRETTY_NAME:-$DISTRO_ID}"

info "Detected OS: ${DISTRO_NAME}"

# ---------------------------------------------------------------------------
# 2. Map to supported family + confirm LTS status
# ---------------------------------------------------------------------------
PKG_FAMILY=""
case "$DISTRO_ID" in
  ubuntu)
    PKG_FAMILY="apt"
    # Ubuntu LTS versions are the even-numbered .04 releases
    if [[ "$DISTRO_VERSION" =~ ^(20\.04|22\.04|24\.04|26\.04)$ ]]; then
      IS_LTS="yes"
    else
      IS_LTS="no (not a recognized Ubuntu LTS release)"
    fi
    ;;
  debian)
    PKG_FAMILY="apt"
    IS_LTS="yes (Debian stable branch)"
    ;;
  rhel|centos|rocky|almalinux)
    PKG_FAMILY="dnf"
    IS_LTS="yes (Enterprise Linux release)"
    ;;
  fedora)
    PKG_FAMILY="dnf"
    IS_LTS="no (Fedora is not an LTS distro, but Docker CE supports it)"
    ;;
  amzn)
    PKG_FAMILY="dnf"
    IS_LTS="yes (Amazon Linux)"
    ;;
  *)
    error "Unsupported or unrecognized distro: ${DISTRO_ID}"
    exit 1
    ;;
esac

info "LTS status: ${IS_LTS}"

if [ -z "$PKG_FAMILY" ]; then
  error "Could not determine package manager for ${DISTRO_ID}."
  exit 1
fi

# ---------------------------------------------------------------------------
# 3. Query the best/official source for the latest available Docker version
# ---------------------------------------------------------------------------
info "Querying Docker's official repository for the latest available version..."

LATEST_VERSION="unknown"

if [ "$PKG_FAMILY" = "apt" ]; then
  TMP_KEYRING_DIR="/etc/apt/keyrings"
  install -m 0755 -d "$TMP_KEYRING_DIR"
  if [ ! -f "${TMP_KEYRING_DIR}/docker.asc" ]; then
    curl -fsSL "https://download.docker.com/linux/${DISTRO_ID}/gpg" -o "${TMP_KEYRING_DIR}/docker.asc" || {
      error "Failed to fetch Docker GPG key. Check network/DNS."
      exit 1
    }
    chmod a+r "${TMP_KEYRING_DIR}/docker.asc"
  fi
  ARCH="$(dpkg --print-architecture)"
  echo "deb [arch=${ARCH} signed-by=${TMP_KEYRING_DIR}/docker.asc] https://download.docker.com/linux/${DISTRO_ID} ${DISTRO_CODENAME} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -qq
  LATEST_VERSION="$(apt-cache madison docker-ce 2>/dev/null | head -n1 | awk -F'|' '{print $2}' | xargs || echo unknown)"

elif [ "$PKG_FAMILY" = "dnf" ]; then
  REPO_DISTRO="$DISTRO_ID"
  [ "$DISTRO_ID" = "rocky" ] || [ "$DISTRO_ID" = "almalinux" ] && REPO_DISTRO="centos"
  [ "$DISTRO_ID" = "amzn" ] && REPO_DISTRO="centos"

  if ! command -v dnf >/dev/null 2>&1; then
    PKG_CMD="yum"
  else
    PKG_CMD="dnf"
  fi

  $PKG_CMD -y install -q dnf-plugins-core >/dev/null 2>&1 || true
  $PKG_CMD config-manager --add-repo "https://download.docker.com/linux/${REPO_DISTRO}/docker-ce.repo" >/dev/null 2>&1 || true
  LATEST_VERSION="$($PKG_CMD list docker-ce --showduplicates 2>/dev/null | grep docker-ce | tail -n1 | awk '{print $2}' || echo unknown)"
fi

if [ -z "$LATEST_VERSION" ] || [ "$LATEST_VERSION" = "unknown" ]; then
  warn "Could not resolve an exact version string from the repo metadata; the latest stable Docker CE will still be installed."
else
  info "Latest available Docker CE version for this OS: ${LATEST_VERSION}"
fi

# ---------------------------------------------------------------------------
# 4. Show summary and ask for confirmation
# ---------------------------------------------------------------------------
echo
echo "-------------------------------------------------------------"
echo " OS               : ${DISTRO_NAME}"
echo " LTS status        : ${IS_LTS}"
echo " Package manager    : ${PKG_FAMILY}"
echo " Docker version to install : ${LATEST_VERSION}"
echo " Components         : docker-ce, docker-ce-cli, containerd.io,"
echo "                        docker-buildx-plugin, docker-compose-plugin"
echo "-------------------------------------------------------------"
echo
read -r -p "Proceed with installation? [y/N]: " CONFIRM
case "$CONFIRM" in
  [yY]|[yY][eE][sS]) ;;
  *) echo "Installation cancelled."; exit 0 ;;
esac

# ---------------------------------------------------------------------------
# 5. Install
# ---------------------------------------------------------------------------
info "Installing Docker..."

if [ "$PKG_FAMILY" = "apt" ]; then
  for pkg in docker.io docker-doc docker-compose docker-compose-v2 podman-docker containerd runc; do
    apt-get remove -y "$pkg" >/dev/null 2>&1 || true
  done
  apt-get install -y ca-certificates curl gnupg >/dev/null
  apt-get update -qq
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

elif [ "$PKG_FAMILY" = "dnf" ]; then
  PKG_CMD="dnf"; command -v dnf >/dev/null 2>&1 || PKG_CMD="yum"
  $PKG_CMD remove -y podman-docker runc 2>/dev/null || true
  $PKG_CMD -y install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi

info "Enabling and starting the Docker service..."
systemctl enable docker >/dev/null 2>&1
systemctl start docker

TARGET_USER="${SUDO_USER:-$USER}"
if [ "$TARGET_USER" != "root" ]; then
  groupadd docker 2>/dev/null || true
  usermod -aG docker "$TARGET_USER"
  warn "Added '${TARGET_USER}' to the docker group. Log out/in (or run 'newgrp docker') for it to take effect."
fi

# ---------------------------------------------------------------------------
# 6. Verify and finish
# ---------------------------------------------------------------------------
INSTALLED_VERSION="$(docker --version 2>/dev/null || echo 'not found')"
COMPOSE_VERSION="$(docker compose version 2>/dev/null || echo 'not found')"

echo
echo "==============================================================="
echo -e " ${GREEN}Docker installation complete.${NC}"
echo " Installed: ${INSTALLED_VERSION}"
echo " Compose:   ${COMPOSE_VERSION}"
echo " Test it:   docker run hello-world"
echo "==============================================================="
