$ErrorActionPreference = 'Stop'
$install = Join-Path $env:RUNNER_TEMP 'Tycho smoke'
$setup = Resolve-Path 'dist/Tycho-v0.18.0-windows-x64.exe'
$arguments = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR=`"$install`""
$result = Start-Process $setup -ArgumentList $arguments -Wait -PassThru
if ($result.ExitCode) { throw "Setup failed with $($result.ExitCode)" }

$binary = Join-Path $install 'tycho.exe'
try {
  $version = & $binary --version
  if ($LASTEXITCODE -or $version -ne '0.18.0') { throw "Unexpected version $version" }
  ruby test/runners/verify_host.rb --target native --offline --group runtime --binary $binary
  if ($LASTEXITCODE) { throw 'Native runtime checks failed' }
} finally {
  $result = Start-Process (Join-Path $install 'unins000.exe') -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
  if ($result.ExitCode -or (Test-Path $binary)) { throw 'Uninstall failed' }
}

$name = Split-Path $setup -Leaf
$hash = (Get-FileHash $setup -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  $name" | Set-Content "$setup.sha256" -Encoding ascii
