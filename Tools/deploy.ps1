<#
    deploy.ps1 - Copy GlassMiniMap (and optionally MinimapProbe) into the Forever AddOns folder.

    The repo keeps "## Version: @project-version@" for the packager; the deployed
    copy gets "dev". The repo copy is never modified.

    The glass material is the embedded LibGlass-1.0. The packager fetches it
    into Libs\LibGlass-1.0 (.pkgmeta externals); for a dev copy this script
    hands that job to the LibGlass checkout's own deploy.ps1, which checks the
    checkout, copies only the shipped files and prints its commit. (GlassChat's
    deploy, trimmed.)

    Which checkout (#72): LibGlass at its .pkgmeta pin, what the release ships.
    The shared Use-LibAt.ps1 -Pin -KeepSet -PassThru makes a clean cached copy
    at the pin (References\Tools; wow-dev-tools#79, #131), prints its commit,
    returns the path and sets nothing in the session. $env:LIBGLASS, when set,
    wins, so Use-LibAt.ps1 -Lib LibGlass -PR <n> -Deploy deploys that pull
    request. If the pin can't be resolved (no network for a pin not cached
    yet), nothing is deployed. -SiblingLibs skips the pin, to try local library
    work: LibGlass is then $env:LIBGLASS, else ..\LibGlass, on whatever branch
    it is.

    MinimapProbe is a ForeverProbe module, so -Probe and -ProbeOnly deploy it
    with ForeverProbe's own deploy.ps1 -Module (#71), from its checkout
    ($env:FOREVERPROBE, else ..\ForeverProbe): the host, then the module, after
    checking it (its TOC's files, luac -p, the ForeverProbe dependency). The
    module's TOC gets ## X-FP-Commit. If it refuses, nothing is copied.

    Usage:
        pwsh Tools/deploy.ps1               # GlassMiniMap
        pwsh Tools/deploy.ps1 -SiblingLibs  # ...with ..\LibGlass as it is
        pwsh Tools/deploy.ps1 -Probe        # ...and MinimapProbe
        pwsh Tools/deploy.ps1 -ProbeOnly    # just MinimapProbe
        pwsh Tools/deploy.ps1 -AddOnsPath "D:\...\_forever_\Interface\AddOns"
#>

param(
    [string]$AddOnsPath = "C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns",
    [switch]$Probe,
    [switch]$ProbeOnly,
    [switch]$SiblingLibs
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path $AddOnsPath)) { Write-Error "AddOns path not found: $AddOnsPath"; exit 1 }

. (Join-Path $PSScriptRoot "LibGlassPin.ps1")
# LibGlass at its .pkgmeta pin (#72), before any library path is read. Use-LibAt.ps1
# -PassThru returns the path (a variable already set is kept and returned as it
# is) and sets nothing, so the caller's session is untouched. If it doesn't
# return LibGlass, the deploy stops here, never falling back to the sibling
# silently (GlassPanel#199). Only -SiblingLibs reads the sibling checkout, and
# -ProbeOnly deploys no library.
$LibGlass = $null
if ($ProbeOnly) {
    # The probe needs no library.
} elseif ($SiblingLibs) {
    $LibGlass = if ($env:LIBGLASS) { $env:LIBGLASS } else { Join-Path (Split-Path -Parent $RepoRoot) "LibGlass" }
} else {
    $useLibAt = "C:\Projects\WoW\References\Tools\Use-LibAt.ps1"
    # A variable set wins over the pin (-KeepSet): say so, since it may be a
    # sibling checkout on any branch (our review of #73). It may also be the pin
    # itself (Use-LibAt.ps1 -Pin -Run sets it), so the line doesn't say which:
    # the pin check after the deploy warns when it's off the pin.
    if ($env:LIBGLASS) {
        Write-Host "LibGlass kept from `$env:LIBGLASS = $env:LIBGLASS (a variable already set wins over the pin; unset it for the pin):" -ForegroundColor Yellow
    } else {
        Write-Host "LibGlass at its .pkgmeta pin (-SiblingLibs for the sibling checkout):" -ForegroundColor Cyan
    }
    $libs = $null
    try {
        $global:LASTEXITCODE = 0
        $libs = & $useLibAt -Repo $RepoRoot -Pin -KeepSet -PassThru |
            Where-Object { $_ -is [Collections.IDictionary] } | Select-Object -Last 1
        if ($LASTEXITCODE -ne 0) { $libs = $null }
    } catch {
        Write-Host $_.Exception.Message -ForegroundColor Red
    }
    if (-not ($libs -and $libs["LIBGLASS"])) {
        Write-Error "LibGlass's pin could not be resolved by $useLibAt; nothing was deployed (-SiblingLibs deploys the sibling checkout)"
        exit 1
    }
    $LibGlass = $libs["LIBGLASS"]
}
$ForeverProbe = if ($env:FOREVERPROBE) { $env:FOREVERPROBE } else { Join-Path (Split-Path -Parent $RepoRoot) "ForeverProbe" }

function Deploy-Addon {
    $dest = Join-Path $AddOnsPath "GlassMiniMap"
    if (-not (Test-Path -LiteralPath (Join-Path $LibGlass "Tools\deploy.ps1"))) {
        Write-Error "LibGlass checkout not found at $LibGlass (clone github.com/Spotnick2/LibGlass there, or set `$env:LIBGLASS)"
        exit 1
    }
    Write-LibGlassPinStatus $RepoRoot $LibGlass "this deploy tests a library the release won't ship"
    # The library first: its deploy checks the checkout and may refuse, and a
    # refusal must leave the deployed addon as it was.
    & pwsh -NoProfile -File (Join-Path $LibGlass "Tools\deploy.ps1") -Addon GlassMiniMap -AddOnsPath $AddOnsPath
    if ($LASTEXITCODE -ne 0) { Write-Error "LibGlass deploy refused; GlassMiniMap was not touched"; exit 1 }
    Write-Host "Deploying GlassMiniMap -> $dest" -ForegroundColor Cyan
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    # The TOC is the list of what ships (subfolders included, e.g. Core\).
    $lua = @(Get-Content -LiteralPath (Join-Path $RepoRoot "GlassMiniMap.toc") | ForEach-Object { $_.Trim() } |
        Where-Object { $_ -notmatch "^#" -and $_ -match "[.]lua$" })
    # Our own textures ship too (Media\*.tga).
    $media = @(Get-ChildItem -LiteralPath (Join-Path $RepoRoot "Media") -Filter *.tga -File -ErrorAction SilentlyContinue |
        ForEach-Object { "Media\" + $_.Name })
    $files = @("GlassMiniMap.toc", "LICENSE") + $lua + $media
    foreach ($f in $files) {
        $src = Join-Path $RepoRoot $f
        $to = Join-Path $dest $f
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $to) | Out-Null
        if ($f -like "*.toc") {
            (Get-Content -LiteralPath $src -Raw) -replace '## Version: @project-version@', '## Version: dev' |
                Set-Content -LiteralPath $to -NoNewline
        } else {
            Copy-Item -LiteralPath $src -Destination $to -Force
        }
        Write-Host "  $f"
    }
    # A Lua file removed from the repo must not linger where the client finds it.
    $keep = $files | ForEach-Object { $_.Replace("/", "\") }
    Get-ChildItem -LiteralPath $dest -File -Recurse | Where-Object { $_.FullName -notlike (Join-Path $dest "Libs\*") } |
        ForEach-Object {
            $rel = $_.FullName.Substring($dest.Length + 1)
            if ($keep -notcontains $rel) {
                Write-Host "  removing stale $rel" -ForegroundColor DarkYellow
                Remove-Item -LiteralPath $_.FullName -Force
            }
        }
}

function Deploy-Probe {
    # The host first: MinimapProbe has ## Dependencies: ForeverProbe, so without
    # it the probe wouldn't load.
    if (-not (Test-Path -LiteralPath (Join-Path $ForeverProbe "Tools\deploy.ps1"))) {
        Write-Error "ForeverProbe checkout not found at $ForeverProbe (clone github.com/Spotnick2/ForeverProbe there, or set `$env:FOREVERPROBE)"
        exit 1
    }
    # ForeverProbe's deploy.ps1 -Module (#71): the host, then the module, after
    # checking it. It copies only what the module's TOC lists and removes the
    # rest there; a refusal copies nothing, the host included.
    & pwsh -NoProfile -File (Join-Path $ForeverProbe "Tools\deploy.ps1") -AddOnsPath $AddOnsPath -Module (Join-Path $RepoRoot "Tools\MinimapProbe")
    if ($LASTEXITCODE -ne 0) { Write-Error "probe deploy refused; ForeverProbe and MinimapProbe were not touched"; exit 1 }
}

if (-not $ProbeOnly) { Deploy-Addon }
if ($Probe -or $ProbeOnly) { Deploy-Probe }

# /reload loads everything a deploy brings, a new addon folder, new textures
# and TOC changes included (#63; the porting guide's section 5).
Write-Host ""
Write-Host "In game:  /reload   then   /gmm help   (probe: /fp mm, procedures: /fp steps)" -ForegroundColor Green
