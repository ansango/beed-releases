#!/usr/bin/env bash
# Installs or upgrades the baremetal Beed server binary on Linux (Debian/Ubuntu/Proxmox LXC).
# Works for both public and private GitHub repositories (auto-uses GITHUB_TOKEN / GH_TOKEN / `gh auth token`).
#
# Public releases repo (default):
#   curl -fsSL https://raw.githubusercontent.com/ansango/beed-releases/main/install.sh | sudo bash
# Private repo override (with `gh` authenticated):
#   curl -fsSL -H "Authorization: Bearer $(gh auth token)" https://raw.githubusercontent.com/ansango/beed/main/scripts/install.sh | sudo BEED_REPO=ansango/beed GITHUB_TOKEN="$(gh auth token)" bash
#
# Optional env vars:
#   BEED_VERSION=v0.0.1      Pin a specific release tag (default: latest GitHub release)
#   GITHUB_TOKEN=...         GitHub token for private repos (auto-detected via `gh auth token` if unset)
#   PORT=8080                HTTP port written to /etc/beed/beed.env on first install
#   DATA_DIR=/var/lib/beed   Local directory for SQLite DB and cached assets
#   SECURE_COOKIE=0          Set to 1 when serving behind an HTTPS reverse proxy
set -euo pipefail

REPO="${BEED_REPO:-ansango/beed-releases}"
BIN_PATH="/usr/local/bin/beed"
ENV_DIR="/etc/beed"
ENV_FILE="${ENV_DIR}/beed.env"
SERVICE_FILE="/etc/systemd/system/beed.service"
PORT="${PORT:-8080}"
DATA_DIR="${DATA_DIR:-/var/lib/beed}"
SECURE_COOKIE="${SECURE_COOKIE:-0}"

if [ "$(uname -s)" != "Linux" ]; then
	echo "ERROR: scripts/install.sh only supports Linux." >&2
	exit 1
fi

if [ "$(id -u)" -ne 0 ]; then
	echo "ERROR: please run as root (e.g. curl -fsSL ... | sudo bash)." >&2
	exit 1
fi

for cmd in curl sha256sum; do
	if ! command -v "${cmd}" >/dev/null 2>&1; then
		echo "ERROR: required command '${cmd}' is not installed." >&2
		exit 1
	fi
done

case "$(uname -m)" in
	x86_64|amd64) ARCH="amd64" ;;
	aarch64|arm64) ARCH="arm64" ;;
	*)
		echo "ERROR: unsupported architecture: $(uname -m)" >&2
		exit 1
		;;
esac

TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
if [ -z "${TOKEN}" ] && command -v gh >/dev/null 2>&1; then
	TOKEN="$(gh auth token 2>/dev/null || true)"
fi

api_get() {
	local url="$1"
	if [ -n "${TOKEN}" ]; then
		curl -fsSL -H "Accept: application/vnd.github+json" -H "Authorization: Bearer ${TOKEN}" "${url}"
	else
		curl -fsSL -H "Accept: application/vnd.github+json" "${url}"
	fi
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

RELEASE_JSON="${TMP_DIR}/release.json"
if [ -n "${BEED_VERSION:-}" ]; then
	TAG="${BEED_VERSION#v}"
	TAG="v${TAG}"
	api_get "https://api.github.com/repos/${REPO}/releases/tags/${TAG}" > "${RELEASE_JSON}"
else
	api_get "https://api.github.com/repos/${REPO}/releases/latest" > "${RELEASE_JSON}"
	TAG="$(sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' "${RELEASE_JSON}" | head -n 1)"
	if [ -z "${TAG}" ]; then
		echo "ERROR: could not determine latest release tag from GitHub (${REPO})." >&2
		exit 1
	fi
fi

# Finds the GitHub API asset URL for a given asset filename in RELEASE_JSON without requiring jq.
find_asset_api_url() {
	local target="$1"
	# Normalize to one key-value pair per line so minified and pretty JSON both work.
	tr '{},' '\n' < "${RELEASE_JSON}" | awk -v target="\"${target}\"" '
		/"url"[[:space:]]*:[[:space:]]*"https:\/\/api\.github\.com\/repos\/[^"]+\/releases\/assets\/[0-9]+"/ {
			match($0, /https:\/\/api\.github\.com\/repos\/[^"]+\/releases\/assets\/[0-9]+/)
			last_url = substr($0, RSTART, RLENGTH)
		}
		/"name"[[:space:]]*:/ {
			if (index($0, target) > 0 && last_url != "") {
				print last_url
				exit
			}
		}
	'
}

download_asset() {
	local name="$1"
	local dest="$2"
	if [ -n "${TOKEN}" ]; then
		local asset_url
		asset_url="$(find_asset_api_url "${name}")"
		if [ -z "${asset_url}" ]; then
			return 1
		fi
		curl -fSL \
			-H "Authorization: Bearer ${TOKEN}" \
			-H "Accept: application/octet-stream" \
			-o "${dest}" \
			"${asset_url}"
	else
		curl -fSL -o "${dest}" "https://github.com/${REPO}/releases/download/${TAG}/${name}"
	fi
}

ASSET="beed-${TAG}-linux-${ARCH}"
CHECKSUMS="beed-${TAG}-checksums.txt"

echo "==> Downloading ${ASSET} (${TAG})..."
if ! download_asset "${ASSET}" "${TMP_DIR}/${ASSET}"; then
	echo "ERROR: could not download ${ASSET} from ${REPO} (${TAG})." >&2
	exit 1
fi

if download_asset "${CHECKSUMS}" "${TMP_DIR}/${CHECKSUMS}" 2>/dev/null; then
	echo "==> Verifying SHA-256 checksum..."
	EXPECTED="$(grep "  ${ASSET}$" "${TMP_DIR}/${CHECKSUMS}" | awk '{print $1}' || true)"
	if [ -n "${EXPECTED}" ]; then
		ACTUAL="$(sha256sum "${TMP_DIR}/${ASSET}" | awk '{print $1}')"
		if [ "${EXPECTED}" != "${ACTUAL}" ]; then
			echo "ERROR: checksum mismatch for ${ASSET} (expected ${EXPECTED}, got ${ACTUAL})." >&2
			exit 1
		fi
		echo "    Checksum OK."
	fi
fi

if ! id -u beed >/dev/null 2>&1; then
	echo "==> Creating system user 'beed'..."
	useradd --system --home-dir "${DATA_DIR}" --shell /usr/sbin/nologin beed
fi

mkdir -p "${DATA_DIR}" "${ENV_DIR}"
chown -R beed:beed "${DATA_DIR}"

if [ ! -f "${ENV_FILE}" ]; then
	echo "==> Writing ${ENV_FILE}..."
	cat > "${ENV_FILE}" <<EOF
PORT=${PORT}
DATA_DIR=${DATA_DIR}
SECURE_COOKIE=${SECURE_COOKIE}
EOF
	chmod 640 "${ENV_FILE}"
	chown root:beed "${ENV_FILE}"
else
	echo "==> Keeping existing ${ENV_FILE}"
fi

if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet beed 2>/dev/null; then
	echo "==> Stopping running beed service for upgrade..."
	systemctl stop beed
fi

install -m 0755 "${TMP_DIR}/${ASSET}" "${BIN_PATH}"

if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
	echo "==> Configuring systemd service (${SERVICE_FILE})..."
	cat > "${SERVICE_FILE}" <<EOF
[Unit]
Description=beed bookmarks & RSS server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=beed
Group=beed
EnvironmentFile=-${ENV_FILE}
ExecStart=${BIN_PATH}
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
	systemctl daemon-reload
	systemctl enable beed >/dev/null 2>&1 || true
	systemctl restart beed
	echo ""
	echo "beed ${TAG} installed and running!"
	echo "  Binary:  ${BIN_PATH}"
	echo "  Config:  ${ENV_FILE}"
	echo "  Data:    ${DATA_DIR}"
	echo "  Status:  systemctl status beed"
	echo "  Logs:    journalctl -u beed -f"
else
	echo ""
	echo "beed ${TAG} installed at ${BIN_PATH} (systemd not detected)."
	echo "Run manually: PORT=${PORT} DATA_DIR=${DATA_DIR} ${BIN_PATH}"
fi
