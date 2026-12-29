#!/bin/sh
set -eu
umask 077

fail() { echo "Tycho: $*" >&2; exit 1; }

bin=$HOME/.local/bin
store=$HOME/.local/share/tycho-install
link=$bin/tycho
previous=
if [ -L "$link" ]; then
  previous=$(readlink "$link")
  case "$previous" in
    "$store"/install.????????/bin/tycho) ;;
    *) fail "Existing link belongs to another installation: $link" ;;
  esac
  previous=${previous%/bin/tycho}
  case "${previous##*/}" in
    install.????????) ;;
    *) fail "Invalid installation path" ;;
  esac
  [ "${previous%/*}" = "$store" ] || fail "Invalid installation path"
elif [ -e "$link" ]; then
  fail "Existing file: $link"
fi

remove() {
  [ -n "$previous" ] || return 0
  rm -f "$previous/bin/tycho" "$previous/LICENSE" "$previous/OPENSSL-LICENSE" \
    "$previous/lib/libssl.3.dylib" "$previous/lib/libcrypto.3.dylib"
  rmdir "$previous/bin" "$previous/lib" "$previous" 2>/dev/null || :
}

if [ "${1:-}" = --uninstall ]; then
  [ -n "$previous" ] || fail "No standalone installation at $link"
  rm "$link"
  remove
  exit 0
fi

version=${1:-}
case "$version" in *[!v0-9.]*) fail "Invalid version" ;; esac
printf '%s\n' "$version" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$' || fail "Usage: install.sh vX.Y.Z | --uninstall"
case "$(uname -s):$(uname -m)" in
  Darwin:arm64) target=macos-arm64 ;;
  Linux:aarch64|Linux:arm64) target=linux-arm64 ;;
  Linux:x86_64) target=linux-x64 ;;
  *) fail "Unsupported operating system or CPU" ;;
esac

name=Tycho-$version-$target.tar.gz
url=https://github.com/firewalker06/tycho/releases/download/$version
mkdir -p "$bin" "$store"
stage=$(mktemp -d "$store/install.XXXXXXXX")
trap 'if [ "$(readlink "$link" || :)" != "$stage/bin/tycho" ]; then rm -rf "$stage"; fi' EXIT
trap 'exit 1' HUP INT TERM
cd "$stage"
for file in "$name" "$name.sha256"; do
  curl -fsSL --proto '=https' --proto-redir '=https' -o "$file" "$url/$file"
done
if command -v sha256sum >/dev/null; then
  digest=$(sha256sum "$name")
else
  digest=$(shasum -a 256 "$name")
fi
[ "$digest" = "$(cat "$name.sha256")" ] || fail "Checksum mismatch"
tar -xzf "$name"
rm "$name" "$name.sha256"
[ "$(./bin/tycho --version)" = "${version#v}" ] || fail "Unexpected version"
ln -s "$stage/bin/tycho" next
mv -f next "$link"
trap - EXIT HUP INT TERM
remove
echo "Installed Tycho $version at $link"
