#!/bin/sh
set -eu
version=${1:?Usage: build.sh vX.Y.Z COMMIT TARGET OUTPUT_DIRECTORY}
revision=${2:?Expected release commit}
target=${3:?Expected linux-arm64 or linux-x64}
output=$(cd "${4:?Expected output directory}" && pwd)
printf '%s\n' "$version" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'
test "$(git rev-parse --verify "refs/tags/$version^{commit}")" = "$revision"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/source" "$work/package" "$work/package/bin"
git archive "$revision" app LICENSE test/runners/build_spinel.sh > "$work/source.tar"
tar -xf "$work/source.tar" -C "$work/source"
cp "$work/source/LICENSE" "$work/package/"
case "$target" in
  linux-arm64|linux-x64)
    arch=${target#linux-}
    if [ "$arch" = x64 ]; then arch=amd64; fi
    docker build --platform "linux/$arch" -f packaging/unix/Dockerfile \
      -o "type=local,dest=$work/package/bin" "$work/source"
    run_installed() {
      docker run --rm --network none --platform "linux/$arch" \
        -v "$work/package/bin/tycho:/tycho:ro" debian:trixie-slim /tycho "$@"
    }
    reported=$(run_installed --version)
    run_installed --icon-licenses > "$work/notices"
    grep -Fq 'Copyright (c) 2026 Lucide Icons and Contributors' "$work/notices"
    grep -Fq 'Copyright (c) 2013-present Cole Bemis' "$work/notices"
    ;;
  *) exit 1 ;;
esac
cd "$work/package"
test "$reported" = "${version#v}"
name=Tycho-$version-$target.tar.gz
COPYFILE_DISABLE=1 tar -czf "$output/$name" bin LICENSE
cd "$output"
shasum -a 256 "$name" > "$name.sha256"
