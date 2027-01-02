param([string]$Version = 'v0.18.0')
$ErrorActionPreference = 'Stop'

if ([Environment]::OSVersion.Platform -ne 'Win32NT' -or
    [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw 'Unsupported platform. Use Windows x64.'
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
