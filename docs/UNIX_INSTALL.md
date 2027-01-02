# Install Tycho from GitHub Releases

Choose a tag on the [release page](https://github.com/firewalker06/tycho/releases).
The examples use v0.18.0. Use the same tag for all files.

Before an upgrade, stop the old service and [back up state](LOCAL_STATE.md#back-up).
Follow the [environment migration](CLI.md#environment-migration) and keep
the same private state directory. Check the version before startup.

## Windows x64

Use Windows PowerShell 5.1 on x64 Windows. For scripted installation,
save the [PowerShell script](../packaging/windows/install.ps1) as
install.ps1 and run it from its directory. It downloads the installer
and checks its SHA-256 digest before installation. It installs Tycho in
`%LOCALAPPDATA%\Programs\Tycho` without a prompt and checks the version there.

```powershell
.\install.ps1 -Version v0.18.0
```

For manual installation, download the Windows x64 installer and its
.sha256 file into one directory. Open PowerShell there and run these commands.

```powershell
$name = 'Tycho-v0.18.0-windows-x64.exe'
$hash = (Get-FileHash -LiteralPath $name -Algorithm SHA256).Hash
if ((Get-Content -Raw -LiteralPath "$name.sha256").Trim() -ne "$hash  $name") {
    throw 'Checksum mismatch'
}
$install = Join-Path $env:LOCALAPPDATA 'Programs\Tycho'
$arguments = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR=`"$install`""
$setup = Start-Process -FilePath ".\$name" -ArgumentList $arguments -Wait -PassThru
if ($setup.ExitCode -ne 0) { throw "Installer exited with code $($setup.ExitCode)" }
```

These commands install Tycho in the default directory without a prompt.
Check the version and start the service.
For upgrades, set the state path to your existing directory.

```powershell
$command = "$env:LOCALAPPDATA\Programs\Tycho\tycho.exe"
& $command --version
$env:TYCHO_STATE_DIR = "$env:LOCALAPPDATA\Tycho\state"
New-Item -ItemType Directory -Force -Path $env:TYCHO_STATE_DIR | Out-Null
& $command serve
```

Open the printed URL. Press Ctrl+C to stop the service.

## Linux requirements

- Linux ARM64 or x64 with glibc 2.38 or later, SQLite 3 (`libsqlite3.so.0`)
  and OpenSSL 3 (`libssl.so.3` and `libcrypto.so.3`). The tested system was
  Debian 13.8 with glibc 2.41. On Debian, install `libsqlite3-0`,
  `libssl3t64`, `curl` and `ca-certificates`.
- A browser for the UI. The installer needs a POSIX shell, curl, tar and
  sha256sum or shasum. The CLI uses curl to contact the host.
- Optional tools include Git for project changes and an agent CLI with
  provider access to run agents. See [CLI settings](CLI.md).

## Standalone installation

Save the [Linux script](../packaging/unix/install.sh) as install.sh.

```sh
version=v0.18.0
sh install.sh "$version"
```

The installer checks the archive against its SHA-256 file before extraction.
It checks the executable version before it changes the link in
`~/.local/bin`. The files are under `~/.local/share/tycho-install`.

## Manual Linux installation

Run `uname -m`. Select linux-x64 for x86_64 or linux-arm64 for aarch64.
Download the archive and its .sha256 file into an empty directory.
Set target to your selection. Use a new directory for each upgrade.

```sh
target=linux-x64
name="Tycho-v0.18.0-$target.tar.gz"
dest="$HOME/.local/share/tycho-v0.18.0"
(
  if command -v sha256sum >/dev/null; then
    digest=$(sha256sum "$name") || exit 1
  else
    digest=$(shasum -a 256 "$name") || exit 1
  fi
  expected=$(cat "$name.sha256") || exit 1
  if ! printf '%s\n' "${digest%% *}" | grep -Eq '^[0-9a-f]{64}$' ||
     [ "$digest" != "${digest%% *}  $name" ] || [ "$digest" != "$expected" ]; then
    echo "Checksum mismatch" >&2
    exit 1
  fi
  mkdir -p "$HOME/.local/share" &&
  mkdir "$dest" &&
  tar -xzf "$name" -C "$dest" &&
  "$dest/bin/tycho" --version
)
```

Check that the version is 0.18.0. For manual installation use
`export PATH="$dest/bin:$PATH"` in place of the first line below.

## First start

```sh
export PATH="$HOME/.local/bin:$PATH"
tycho --version
export TYCHO_STATE_DIR="$HOME/.local/share/tycho-next"
mkdir -p "$TYCHO_STATE_DIR"
chmod 700 "$TYCHO_STATE_DIR"
tycho serve
```

Open the printed URL. Press Ctrl+C to stop the host. Use the same state
directory on each start. If you already use Tycho, set this variable to
your existing private state directory.

Stop the host before an upgrade. Repeat the installation with the new
version. To remove the standalone installation, run `sh install.sh --uninstall`.
The installer leaves the state directory in place.

## Homebrew

After a successful scripted installation, the script offers to remove
Homebrew Tycho versions earlier than 0.18.0. Enter y to remove the package
and its command. Press Enter to keep it. The script keeps other packages,
your state and your settings.

For manual installation, check `brew list --versions tycho`. If you choose
to remove a version earlier than 0.18.0, run this command to keep other packages.

```sh
HOMEBREW_NO_AUTOREMOVE=1 brew uninstall tycho
```

Use `command -v tycho` to check the active command. Put the new bin
directory first on PATH or use the full path to the new executable.

A maintainer can add the generated `tycho.rb` to a tap. Once the tap is
available, use its full formula name with `brew install`, `brew upgrade`
and the uninstall command above. Homebrew checks the same archive against
the digest in the formula. Use the first start commands above with Homebrew
on your PATH.

## Prepare release files locally

From the root of the packaging checkout, fetch the release tag. Use the
full commit ID from the Windows release. The build checks the tag and
exports the host, license and Spinel build script from that commit. The
native host includes the web assets. Use Docker for both Linux targets.

```sh
mkdir -p build/unix
version=v0.18.0
revision=ed535ef5a16b90fc5aabb6706d12caaabd57e834
for target in linux-arm64 linux-x64; do
  packaging/unix/build.sh "$version" "$revision" "$target" build/unix || exit 1
done
cp packaging/unix/install.sh build/unix/
(cd build/unix && shasum -a 256 install.sh > install.sh.sha256)
ruby packaging/unix/formula.rb "$version" build/unix > build/unix/tycho.rb
```

Generate the checksums and formula from the final archives. These commands
only prepare files locally.
