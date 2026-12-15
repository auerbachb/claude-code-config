#!/usr/bin/env bash
# Cloud environment setup for the claude-code-config harness (Issue #2817).
# Paste this whole file into the cloud environment's Setup script field.
# Runs as root before Claude starts. Safe to run twice. Holds no secrets:
# the setup script cannot read the environment's secrets anyway.
set -euo pipefail

SHELLCHECK_VERSION=v0.11.0
SHELLCHECK_SHA256_X86_64=8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198
SHELLCHECK_SHA256_AARCH64=12b331c1d2db6b9eb13cfca64306b1b157a86eb69db83023e261eaa7e7c14588
CODERABBIT_VERSION=0.9.9       # vendor installer verifies the release signature
start=$(date +%s)

# 1. Tools the harness scripts expect. Fail loudly rather than install unvetted copies.
for t in jq gh python3 git curl unzip openssl; do
  command -v "$t" >/dev/null || { echo "setup: missing required tool: $t" >&2; exit 1; }
done

# 2. shellcheck, pinned release from GitHub, checksum-verified.
if ! grep -q "version: ${SHELLCHECK_VERSION#v}" <<<"$(shellcheck --version 2>/dev/null || true)"; then
  arch=$(uname -m)
  case "$arch" in
    x86_64)  sum=$SHELLCHECK_SHA256_X86_64 ;;
    aarch64) sum=$SHELLCHECK_SHA256_AARCH64 ;;
    *) echo "setup: no pinned shellcheck for $arch" >&2; exit 1 ;;
  esac
  tmp=$(mktemp -d)
  f="shellcheck-${SHELLCHECK_VERSION}.linux.${arch}.tar.xz"
  curl -fsSL -o "$tmp/$f" \
    "https://github.com/koalaman/shellcheck/releases/download/${SHELLCHECK_VERSION}/$f"
  echo "$sum  $tmp/$f" | sha256sum -c - >/dev/null
  tar -xJf "$tmp/$f" -C "$tmp"
  install -m 0755 "$tmp/shellcheck-${SHELLCHECK_VERSION}/shellcheck" /usr/local/bin/shellcheck
  rm -rf "$tmp"
fi

# 3. CodeRabbit CLI via the vendor installer (pre-vetted in safety.md). Downloaded
# to a file and run, never piped. Not the npm wrapper: it needs Node >= 24.6.
if ! grep -qx "$CODERABBIT_VERSION" <<<"$(coderabbit --version 2>/dev/null || true)"; then
  tmp=$(mktemp -d)
  curl -fsSL -o "$tmp/install.sh" https://cli.coderabbit.ai/install.sh
  CODERABBIT_VERSION=$CODERABBIT_VERSION CODERABBIT_INSTALL_DIR=/usr/local/bin \
    sh "$tmp/install.sh" </dev/null >/dev/null
  rm -rf "$tmp"
fi

# CodeAnt CLI is left out on purpose: it installs its own network agent, which
# ignores the cloud proxy, so every review call fails (cloud/README.md).

shellcheck --version | sed -n 2p
coderabbit --version
echo "setup: done in $(( $(date +%s) - start ))s"
