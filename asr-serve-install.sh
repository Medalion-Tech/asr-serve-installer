#!/usr/bin/env bash
set -euo pipefail

registry="${ASR_SERVE_REGISTRY:-registry.medalion.app}"
project="${ASR_SERVE_PROJECT:-asr-serve}"
repository="${ASR_SERVE_REPOSITORY:-asr-serve-native}"
channel="${ASR_SERVE_CHANNEL:-stable}"
version="${ASR_SERVE_VERSION:-}"
oras_version="${ORAS_VERSION:-1.3.2}"

detect_platform() {
  os="$(uname -s)"
  arch="$(uname -m)"
  case "$os:$arch" in
    Darwin:arm64) echo "macos-arm64" ;;
    Linux:x86_64) echo "linux-x86_64-cuda12" ;;
    *) echo "unsupported platform: $os $arch" >&2; exit 1 ;;
  esac
}

install_oras() {
  if command -v oras >/dev/null 2>&1; then
    command -v oras
    return
  fi

  os="$(uname -s)"
  arch="$(uname -m)"
  case "$os:$arch" in
    Darwin:arm64) asset="oras_${oras_version}_darwin_arm64.tar.gz" ;;
    Linux:x86_64) asset="oras_${oras_version}_linux_amd64.tar.gz" ;;
    *) echo "unsupported platform for oras: $os $arch" >&2; exit 1 ;;
  esac

  tmp="$(mktemp -d)"
  url="https://github.com/oras-project/oras/releases/download/v${oras_version}/${asset}"
  curl -fsSL "$url" -o "$tmp/oras.tar.gz"
  tar -xzf "$tmp/oras.tar.gz" -C "$tmp" oras
  echo "$tmp/oras"
}

disable_legacy_service() {
  case "$(uname -s)" in
    Darwin)
      legacy_plist="/Library/LaunchDaemons/ai.medalion.whisper-gateway.plist"
      if [[ -f "$legacy_plist" ]]; then
        echo "Disabling legacy whisper-gateway service"
        launchctl bootout system "$legacy_plist" >/dev/null 2>&1 || true
        mv -f "$legacy_plist" "$legacy_plist.disabled"
      fi
      ;;
    Linux)
      legacy_unit="/etc/systemd/system/whisper-gateway.service"
      if [[ -f "$legacy_unit" ]]; then
        echo "Disabling legacy whisper-gateway service"
        systemctl disable --now whisper-gateway >/dev/null 2>&1 || true
        mv -f "$legacy_unit" "$legacy_unit.disabled"
        systemctl daemon-reload >/dev/null 2>&1 || true
      fi
      ;;
  esac
}

platform="${ASR_SERVE_PLATFORM:-$(detect_platform)}"
if [[ -n "$version" ]]; then
  tag="${platform}-${version}"
else
  tag="${platform}-${channel}"
fi

oras="$(install_oras)"
artifact="${registry}/${project}/${repository}:${tag}"
work="$(mktemp -d)"

echo "Downloading $artifact"
"$oras" pull "$artifact" -o "$work"

archive="$(find "$work" -maxdepth 1 -name "asr-serve-*.tar.gz" | head -1)"
checksum="$archive.sha256"
if [[ -z "$archive" || ! -f "$checksum" ]]; then
  echo "release archive or checksum missing in artifact" >&2
  exit 1
fi

(
  cd "$work"
  shasum -a 256 -c "$(basename "$checksum")"
  tar -xzf "$(basename "$archive")"
)

bin="$(find "$work" -type f -name asr-serve -perm -111 | head -1)"
if [[ -z "$bin" ]]; then
  echo "asr-serve binary missing in release archive" >&2
  exit 1
fi

install -m 0755 "$bin" /usr/local/bin/asr-serve
disable_legacy_service
/usr/local/bin/asr-serve install-service

cat <<'EOF'
asr-serve installed.

Next:
  sudo asr-serve configure --license XXXXX
  sudo asr-serve start

Optional API key:
  sudo asr-serve auth set-key sk-your-local-key
EOF
