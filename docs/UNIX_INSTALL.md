# Tycho on Linux

The following commands are for a release that includes the Linux archives.
The original [v0.18.0 release](https://github.com/firewalker06/tycho/releases/tag/v0.18.0)
has a Windows installer. The Linux builds use the same release source.

## Requirements

- Linux ARM64 or x64 with glibc 2.38 or later, SQLite 3 (`libsqlite3.so.0`)
  and OpenSSL 3 (`libssl.so.3` and `libcrypto.so.3`). The tested system was
  Debian 13.8 with glibc 2.41. On Debian, install `libsqlite3-0`,
  `libssl3t64`, `curl` and `ca-certificates`.
- A browser for the UI. The installer needs a POSIX shell, curl, tar and
  sha256sum or shasum. The CLI uses curl to contact the host.
- Optional tools include Git for project changes and an agent CLI with
  provider access to run agents. See [CLI settings](CLI.md).

## Standalone installation

Set the version to a release with Linux assets. Download the installer from
the same release and check its checksum before you run it.

```sh
version=vX.Y.Z
base="https://github.com/firewalker06/tycho/releases/download/$version"
curl -fsSLO "$base/install.sh"
curl -fsSLO "$base/install.sh.sha256"
sha256sum -c install.sh.sha256 && sh install.sh "$version"
```

The installer checks the archive against its SHA-256 file before extraction.
It checks the executable version before it changes the link in
`~/.local/bin`. The files are under `~/.local/share/tycho-install`.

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

A maintainer can add the generated `tycho.rb` to a tap. Once the tap is
available, use its full formula name with `brew install`, `brew upgrade`
and `brew uninstall`. Homebrew checks the same archive against the digest
in the formula. Use the first start commands above with Homebrew on your PATH.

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
