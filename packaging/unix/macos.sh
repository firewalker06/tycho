#!/bin/sh
set -eu
cd "${1:?Expected package directory}"
openssl=$(brew --prefix openssl@3)
mkdir lib
cp "$openssl/LICENSE.txt" OPENSSL-LICENSE
for library in libssl.3.dylib libcrypto.3.dylib; do
  cp "$openssl/lib/$library" lib/
  chmod u+w "lib/$library"
  install_name_tool -id "@rpath/$library" "lib/$library"
done
for file in bin/tycho lib/libssl.3.dylib; do
  for path in $(otool -L "$file" | awk '/\/lib(ssl|crypto)\.3\.dylib / && $1 ~ /^\// {print $1}'); do
    install_name_tool -change "$path" "@loader_path/../lib/${path##*/}" "$file"
  done
done
for file in lib/libcrypto.3.dylib lib/libssl.3.dylib bin/tycho; do
  if [ -n "${TYCHO_SIGNING_IDENTITY:-}" ]; then
    codesign --force --timestamp --options runtime --sign "$TYCHO_SIGNING_IDENTITY" "$file"
  else
    codesign --force --sign - "$file"
  fi
  codesign --verify --strict "$file"
  otool -L "$file"
done
