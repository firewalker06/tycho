$ErrorActionPreference = 'Stop'
$install = Join-Path $env:RUNNER_TEMP 'Tycho smoke'
$setup = Resolve-Path 'dist/Tycho-v0.18.0-windows-x64.exe'
$arguments = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR=`"$install`""
$result = Start-Process $setup -ArgumentList $arguments -Wait -PassThru
if ($result.ExitCode) { throw "Setup failed with $($result.ExitCode)" }

$binary = Join-Path $install 'tycho.exe'
try {
  foreach ($library in Get-ChildItem build -Filter '*.dll' -File) {
    $installed = Join-Path $install $library.Name
    $handle = [System.Runtime.InteropServices.NativeLibrary]::Load($installed)
    [System.Runtime.InteropServices.NativeLibrary]::Free($handle)
    Write-Host "Loaded $($library.Name)"
  }
  $version = & $binary --version
  if ($LASTEXITCODE -or $version -ne '0.18.0') { throw "Unexpected version $version" }
  # MSYS2 reports /d/... paths. Use the native tools for the Windows fixtures.
  $ruby = Join-Path $env:RUNNER_TOOL_CACHE 'Ruby/4.0.10/x64/bin/ruby.exe'
  $git = Join-Path $env:ProgramFiles 'Git/cmd'
  $env:Path = "$(Split-Path $ruby);$git;$env:Path"
  $env:TYCHO_SQLITE_LIBRARY = (Resolve-Path "$install/libsqlite3-*.dll").Path
  & $ruby test/runners/verify_host.rb --target native --offline --group runtime --binary $binary
  if ($LASTEXITCODE) { throw 'Native runtime checks failed' }
} finally {
  $result = Start-Process (Join-Path $install 'unins000.exe') -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -PassThru
  if ($result.ExitCode -or (Test-Path $binary)) { throw 'Uninstall failed' }
  if (Get-ChildItem $install -Filter '*.dll' -File -ErrorAction SilentlyContinue) {
    throw 'Uninstall left DLLs behind'
  }
  Write-Host 'Uninstall removed the executable and DLLs'
}

$name = Split-Path $setup -Leaf
$hash = (Get-FileHash $setup -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  $name" | Set-Content "$setup.sha256" -Encoding ascii
