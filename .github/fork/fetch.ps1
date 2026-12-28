# Install this fork's newest Windows x64 build unless it is already here, and print its folder.
# Run it at the start of every job and use the printed folder until the job ends:
#   $build = powershell -NoProfile -ExecutionPolicy Bypass -File fetch.ps1
#   if ($LASTEXITCODE -eq 0) { $env:PATH = "$build;$env:PATH" }
# If an update fails it prints the last build used. It fails only when there is none.
$ErrorActionPreference = 'Stop'
$releases = if ($env:BLOODSHOT_FORK_RELEASES) { $env:BLOODSHOT_FORK_RELEASES } else { 'https://github.com/SmartSpatial/bloodshot/releases' }
$root = if ($env:BLOODSHOT_FORK_DIR) { $env:BLOODSHOT_FORK_DIR } else { "$env:LOCALAPPDATA\bloodshot-rtx" }
$tmp = Join-Path $root ('.new-' + [guid]::NewGuid().ToString('N'))

function Get-Asset([string]$Path, [string]$Name) {
    & "$env:SystemRoot\System32\curl.exe" -fsSL --retry 3 --connect-timeout 20 --speed-limit 1000 --speed-time 60 -o "$tmp\$Name" "$releases/$Path"
    if ($LASTEXITCODE -ne 0) { throw "cannot download $Path" }
}

try {
    try {
        New-Item -ItemType Directory -Force -Path "$tmp\build" | Out-Null
        Get-Asset 'latest/download/SHA256SUMS' 'SHA256SUMS'
        $sum = Select-String -LiteralPath "$tmp\SHA256SUMS" -Pattern '^([0-9a-f]{64})  bloodshot-([0-9][0-9A-Za-z.-]*)-windows-x64\.zip$'
        if (-not $sum) { throw 'the latest release has no Windows build' }
        $sha256, $version = $sum.Matches[0].Groups[1, 2].Value
        $build = Join-Path $root $version

        if (-not (Test-Path -LiteralPath $build)) {
            $archive = "bloodshot-$version-windows-x64.zip"
            Get-Asset "download/$version/$archive" $archive
            if ((Get-FileHash -LiteralPath "$tmp\$archive" -Algorithm SHA256).Hash -ne $sha256) { throw "$version has the wrong SHA-256" }
            & "$env:SystemRoot\System32\tar.exe" -xf "$tmp\$archive" -C "$tmp\build"
            if ($LASTEXITCODE -ne 0) { throw "cannot unpack $version" }
            if ((& "$tmp\build\bloodshot.exe" --version) -ne "bloodshot $version") { throw "$version does not start" }
            # Another job may have installed it in the meantime.
            try { [IO.Directory]::Move("$tmp\build", $build) } catch { if (-not (Test-Path -LiteralPath $build)) { throw } }
        }
    } catch {
        $build = Get-ChildItem $root -Directory -Filter '0*' -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime | Select-Object -Last 1 -ExpandProperty FullName
        $end = if ($build) { 'so this is the last build used' } else { 'and no build is installed' }
        [Console]::Error.WriteLine("fetch.ps1: $_, $end")
        if (-not $build) { exit 1 }
    }
    # Each run touches the build it prints, so the last one used is the newest folder and is not removed.
    (Get-Item -LiteralPath $build).LastWriteTime = Get-Date
    $build

    # Remove builds that no job asked for in a week and that nothing has open. Windows moves even the
    # folder of a running program, but doesn't let anyone else write to that program. They go with
    # $tmp, so that an interrupted removal never leaves half a build under its name.
    Get-ChildItem $root -Directory -Force | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-7) } | ForEach-Object {
        $old = $_
        try {
            Get-ChildItem -LiteralPath $old.FullName -File -Recurse | ForEach-Object { [IO.File]::Open($_.FullName, 'Open', 'ReadWrite', 'None').Close() }
            [IO.Directory]::Move($old.FullName, "$tmp\$($old.Name)")
        } catch { [Console]::Error.WriteLine("fetch.ps1: $($old.Name) is still in use") }
    }
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
exit 0
