param(
    [string]$Pdk = "sky130A",
    [string]$Image = "ghcr.io/librelane/librelane:3.0.19",
    [string]$PdkRoot = (Join-Path $env:USERPROFILE ".ciel"),
    [string]$PdkVolume = "librelane_pdk_cache",
    [string]$RunTag = "",
    [int]$Jobs = 0
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot  = (Resolve-Path (Join-Path $ScriptDir "..\..")).Path
$ConfigRel = "asic/librelane/config.json"

if ($Jobs -le 0) {
    $Jobs = [Environment]::ProcessorCount
    if ($Jobs -lt 1) { $Jobs = 4 }
}

if ($RunTag -eq "") {
    $RunTag = "RUN_" + (Get-Date -Format "yyyy-MM-dd_HH-mm-ss")
}

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Write-Error "Docker CLI not found. Install Docker Desktop and ensure 'docker' is on PATH."
    exit 1
}

$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"

& docker info > $null 2>&1
if ($LASTEXITCODE -ne 0) {
    $ErrorActionPreference = $prevEap
    Write-Error "Docker daemon is not running. Start Docker Desktop (with WSL2 enabled) and retry."
    exit 1
}

& docker image inspect $Image > $null 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "Pulling LibreLane image: $Image"
    & docker pull $Image
    if ($LASTEXITCODE -ne 0) {
        $ErrorActionPreference = $prevEap
        Write-Error "Failed to pull $Image."
        exit 1
    }
}

& docker volume inspect $PdkVolume > $null 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "Creating fast native-ext4 Docker volume for PDK cache: $PdkVolume"
    & docker volume create $PdkVolume > $null
}

$SeedHostPdk = Test-Path (Join-Path $PdkRoot "ciel")
if ($SeedHostPdk) {
    $PdkRootAbs = (Resolve-Path $PdkRoot).Path
    & docker run --rm `
        -v "${PdkVolume}:/pdk" `
        -v "${PdkRootAbs}:/host_pdk:ro" `
        $Image `
        bash -c 'test -d /pdk/ciel || cp -a /host_pdk/. /pdk/'
}

Write-Host "Running LibreLane ($Pdk) on $ConfigRel ..."
Write-Host "  Hardware   : $Jobs logical CPU threads (native Linux ext4 scratch + PDK volume)"
Write-Host "  Run tag    : $RunTag"
Write-Host "  Output dir : $RepoRoot\asic\librelane\runs\$RunTag"

& docker run --rm `
    --cpus="$Jobs" `
    -v "${RepoRoot}:/work" `
    -v "${PdkVolume}:/pdk" `
    -e "PDK_ROOT=/pdk" `
    -e "PDK_NAME=$Pdk" `
    -e "RUN_TAG=$RunTag" `
    -e "JOBS=$Jobs" `
    -e "OMP_NUM_THREADS=$Jobs" `
    -w /work `
    $Image `
    bash /work/asic/librelane/container_run.sh

$runExit = $LASTEXITCODE
$ErrorActionPreference = $prevEap
exit $runExit
