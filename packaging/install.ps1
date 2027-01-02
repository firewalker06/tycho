#!/bin/sh
# The shell redirects the quoted text to /dev/null. PowerShell sees
# a string followed by a block comment that ends at the Windows code.
echo \" > /dev/null " <#"
set -eu
umask 077

fail() { echo "Tycho: $*" >&2; exit 1; }

case "$(uname -s):$(uname -m)" in
  Linux:aarch64|Linux:arm64) target=linux-arm64 ;;
  Linux:x86_64) target=linux-x64 ;;
  *) fail "Unsupported platform. Use Linux x64 or ARM64." ;;
esac

[ "$#" -le 1 ] || fail "Usage: ./install.ps1 [vX.Y.Z | --uninstall]"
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
  rm -f "$previous/bin/tycho" "$previous/LICENSE"
  rmdir "$previous/bin" "$previous" 2>/dev/null || :
}

if [ "${1:-}" = --uninstall ]; then
  [ -n "$previous" ] || fail "No standalone installation at $link"
  rm "$link"
  remove
  exit 0
fi

version=${1-v0.18.0}
case "$version" in *[!v0-9.]*) fail "Invalid version" ;; esac
printf '%s\n' "$version" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$' || fail "Expected a release tag such as v0.18.0."
name=Tycho-$version-$target.tar.gz
url=https://github.com/firewalker06/tycho/releases/download/$version
mkdir -p "$bin" "$store"
stage=$(mktemp -d "$store/install.XXXXXXXX")
trap 'if [ "$(readlink "$link" || :)" != "$stage/bin/tycho" ]; then rm -rf "$stage"; fi' EXIT
trap 'exit 1' HUP INT TERM
cd "$stage"
for file in "$name" "$name.sha256"; do
  curl -fsSL --proto '=https' --proto-redir '=https' -o "$file" "$url/$file" ||
    fail "Cannot download $file"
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
if command -v brew >/dev/null; then
  package=$(brew list --versions tycho 2>/dev/null) || package=
  old=$(printf '%s\n' "$package" | awk '
    NF == 2 && $1 == "tycho" && $2 ~ /^0\.[0-9]+\.[0-9]+$/ {
      split($2, parts, ".")
      if (parts[2] < 18) print $2
    }')
  if [ -n "$old" ]; then
    printf 'Remove Homebrew Tycho %s and its command? Other packages, state and settings stay intact. [y/N] ' "$old" >&2
    if read -r answer && [ "$answer" = y ]; then
      HOMEBREW_NO_AUTOREMOVE=1 brew uninstall tycho || fail "Homebrew removal failed. Installed at $link"
    fi
  fi
  if [ -n "$package" ]; then
    echo "Use $link directly or put $bin first on PATH to avoid command conflicts."
  fi
fi
echo "Installed Tycho $version at $link"
exit 0
#>

$ErrorActionPreference = 'Stop'

if ([Environment]::OSVersion.Platform -ne 'Win32NT' -or
    [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw 'Unsupported platform. Use Windows x64.'
}
if ($args.Count -gt 1) {
    throw 'Usage: ./install.ps1 [vX.Y.Z]'
}
$Version = 'v0.18.0'
if ($args.Count -eq 1) {
    $Version = $args[0]
}
if ($Version -notmatch '\Av[0-9]+\.[0-9]+\.[0-9]+\z') {
    throw 'Expected a release tag such as v0.18.0.'
}

$name = "Tycho-$Version-windows-x64.exe"
$base = "https://github.com/firewalker06/tycho/releases/download/$Version"
$folder = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $folder | Out-Null
try {
    $installer = Join-Path $folder $name
    foreach ($file in $name, "$name.sha256") {
        Invoke-WebRequest -UseBasicParsing -Uri "$base/$file" -OutFile (Join-Path $folder $file)
    }
    $checksum = (Get-Content -Raw -LiteralPath "$installer.sha256").Trim()
    $hash = (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash
    if ($checksum -ne "$hash  $name") {
        throw "Checksum mismatch for $name"
    }
    $install = Join-Path $env:LOCALAPPDATA 'Programs\Tycho'
    $arguments = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR=`"$install`""
    $process = Start-Process -FilePath $installer -ArgumentList $arguments -Wait -PassThru
    if ($process.ExitCode -ne 0) {
        throw "Installer exited with code $($process.ExitCode)"
    }
    $command = Join-Path $install 'tycho.exe'
    $installed = & $command --version
    if ($LASTEXITCODE -ne 0 -or $installed -ne $Version.Substring(1)) {
        throw "Cannot verify Tycho $Version at $command"
    }
    Write-Output "Installed Tycho $Version at $command"
} finally {
    Remove-Item -LiteralPath $folder -Recurse -Force
}
