#!/bin/sh
set -eu

# Usage: ci_scripts/install-swiftlint.sh <prefix>
#
# Installs SwiftLint into <prefix>/bin. Callers put <prefix>/bin on their own
# PATH — a child process cannot do it for them.
# .github/workflows/ci.yml and ci_scripts/ci_post_clone.sh both call this, so
# the version and its checksums have exactly one home and cannot drift apart.

VERSION="0.65.1"
# SHA-256 of each release asset. A GitHub release asset is mutable, so the
# version in the URL pins a name; these pin the bytes that get executed.
SHA256_DARWIN="c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0"
SHA256_LINUX_AMD64="caeed6f4a679c35539ffaf124f6c4ab4a8416917f7d8796279dc52b74026059d"
SHA256_LINUX_ARM64="9ffa52f478e6d8eb485d37d14715ffac90abc81c58f3370d598bf75be05605f8"

prefix="${1:-}"
if [ -z "$prefix" ]; then
  echo "usage: $0 <prefix>" >&2
  exit 2
fi

case "$(uname -s)/$(uname -m)" in
  Darwin/*)
    asset="portable_swiftlint.zip"
    binary="swiftlint"
    sha256="$SHA256_DARWIN"
    ;;
  Linux/x86_64)
    asset="swiftlint_linux_amd64.zip"
    binary="swiftlint-static"
    sha256="$SHA256_LINUX_AMD64"
    ;;
  Linux/aarch64|Linux/arm64)
    asset="swiftlint_linux_arm64.zip"
    binary="swiftlint-static"
    sha256="$SHA256_LINUX_ARM64"
    ;;
  *)
    echo "$0: no pinned swiftlint asset for $(uname -s)/$(uname -m)" >&2
    exit 2
    ;;
esac

sha256_check() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 -c -
  else
    sha256sum -c -
  fi
}

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

# --fail so an HTTP error page is not silently unzipped as if it were the
# archive; --show-error so the reason reaches the build log. --retry-all-errors
# because --retry alone skips failures it doesn't count as transient, such
# as a failed TLS handshake (exit 35), which the Xcode Cloud VM does hit.
curl --fail --silent --show-error --location --retry 3 --retry-all-errors \
  -o "$workdir/swiftlint.zip" \
  "https://github.com/realm/SwiftLint/releases/download/${VERSION}/${asset}"

echo "${sha256}  ${workdir}/swiftlint.zip" | sha256_check

# portable_swiftlint.zip holds the universal macOS `swiftlint` binary at its root;
# swiftlint_linux_*.zip ships `swiftlint-static`, which embeds SwiftSyntax and runs
# without libsourcekitdInProc.so — no installer, no sudo.
unzip -q "$workdir/swiftlint.zip" "$binary" -d "$workdir/pkg"
mkdir -p "$prefix/bin"
cp "$workdir/pkg/$binary" "$prefix/bin/swiftlint"
chmod +x "$prefix/bin/swiftlint"
