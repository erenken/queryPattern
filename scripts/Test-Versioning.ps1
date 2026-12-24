$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$githubEnvironment = @{}
Get-ChildItem Env: | Where-Object Name -Like 'GITHUB_*' | ForEach-Object { $githubEnvironment[$_.Name] = $_.Value }
$ci = $env:CI
& "$PSScriptRoot/Assert-StableRelease.ps1" -Version '1.2.3' -Branch main
foreach ($invalidVersion in @('1.2.3-alpha.1', '1.2.3+build', '1.2.3.4', '01.2.3')) {
    $rejected = $false
    try { & "$PSScriptRoot/Assert-StableRelease.ps1" -Version $invalidVersion -Branch main } catch { $rejected = $true }
    if (!$rejected) { throw "Release guard accepted invalid version: $invalidVersion" }
}
$rejected = $false
try { & "$PSScriptRoot/Assert-StableRelease.ps1" -Version '1.2.3' -Branch work/preview } catch { $rejected = $true }
if (!$rejected) { throw 'Release guard accepted a non-main branch.' }
Write-Host 'Verified stable-only release guard rejects prereleases, metadata, invalid versions and non-main branches.'
function Invoke-Git {
    & git -C $scratch @args
    if ($LASTEXITCODE -ne 0) { throw "git failed: $args" }
}
function Add-Commit([string]$Message) {
    Invoke-Git -c user.name=VersionTests -c user.email=version-tests@example.invalid -c commit.gpgsign=false commit --allow-empty -m $Message
}
function Assert-Version([string]$Expected) {
    $json = & dotnet gitversion $scratch --config "$scratch/GitVersion.yml" --output json --no-fetch --no-normalize --no-cache
    if ($LASTEXITCODE -ne 0) { throw "GitVersion failed: $json" }
    $version = ($json -join "`n") | ConvertFrom-Json
    if ($version.SemVer -cne $Expected) { throw "Expected $Expected, got $($version.SemVer)" }
    Write-Host "Verified $Expected"
}
try {
    # GitVersion uses GitHub ref variables even for this isolated scratch repository.
    Get-ChildItem Env: | Where-Object Name -Like 'GITHUB_*' | ForEach-Object { Remove-Item "Env:$($_.Name)" }
    # GitVersion also detects generic CI=true independently of GitHub variables.
    Remove-Item Env:CI -ErrorAction SilentlyContinue
    [System.IO.Directory]::CreateDirectory($scratch) | Out-Null
    Invoke-Git init --initial-branch=main
    Copy-Item "$root/GitVersion.yml" "$scratch/GitVersion.yml"
    # Keep this regression scenario after the real 1.0.0 hint is retired.
    $configuration = Get-Content "$scratch/GitVersion.yml" -Raw
    $configuration = $configuration -replace '(?m)^  next-version:.*\r?\n', ''
    Set-Content "$scratch/GitVersion.yml" ($configuration.Replace("calculation:", "calculation:`n  next-version: 1.0.0")) -NoNewline
    Invoke-Git add GitVersion.yml
    Add-Commit 'Initial release'
    Invoke-Git tag v0.1.6
    Assert-Version '0.1.6'
    Invoke-Git checkout -b work/net11
    Set-Content "$scratch/frameworks.txt" 'net10.0;net11.0'
    Invoke-Git add frameworks.txt
    Add-Commit 'Drop .NET 8 and add .NET 11'
    Assert-Version '1.0.0-alpha.net11.1'
    Invoke-Git checkout main
    Invoke-Git merge --squash work/net11
    Add-Commit 'Drop .NET 8 and add .NET 11 (squashed without a version directive)'
    Assert-Version '1.0.0'
    Invoke-Git tag v1.0.0
    Assert-Version '1.0.0'
    Set-Content "$scratch/GitVersion.yml" $configuration -NoNewline
    Invoke-Git add GitVersion.yml
    Add-Commit 'Remove the completed next-version hint'
    Assert-Version '1.0.1'
    Invoke-Git tag v1.2.3
    Assert-Version '1.2.3'
    Add-Commit 'Patch change'
    Assert-Version '1.2.4'
    Invoke-Git tag v1.2.4
    Assert-Version '1.2.4'
    Assert-Version '1.2.4'
    Add-Commit 'Next patch change'
    Assert-Version '1.2.5'
    Invoke-Git tag v1.2.5
    Add-Commit 'New feature +semver: minor'
    Assert-Version '1.3.0'
    Invoke-Git tag v1.3.0
    Add-Commit 'Breaking change +semver: major'
    Assert-Version '2.0.0'
    Invoke-Git tag v2.0.0
    Invoke-Git checkout -b work/version-preview
    Add-Commit 'Preview change'
    $json = & dotnet gitversion $scratch --config "$scratch/GitVersion.yml" --output json --no-fetch --no-normalize --no-cache
    if ($LASTEXITCODE -ne 0) { throw 'GitVersion preview calculation failed.' }
    $preview = ($json -join "`n") | ConvertFrom-Json
    if ($preview.SemVer -notmatch '^2\.0\.1-alpha\.version-preview\.[0-9]+$') {
        throw "Expected a branch preview, got $($preview.SemVer)"
    }
    Write-Host "Verified preview: $($preview.SemVer)"
    Invoke-Git checkout main
    Invoke-Git -c user.name=VersionTests -c user.email=version-tests@example.invalid -c commit.gpgsign=false merge --no-ff work/version-preview -m 'Merge preview +semver: minor'
    Assert-Version '2.1.0'
    Invoke-Git tag v2.1.0
    Invoke-Git checkout -b pull/123
    Add-Commit 'Pull request preview'
    Assert-Version '2.1.1-pr123.1'
} finally {
    Get-ChildItem Env: | Where-Object Name -Like 'GITHUB_*' | ForEach-Object { Remove-Item "Env:$($_.Name)" }
    foreach ($name in $githubEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $githubEnvironment[$name], 'Process') }
    if ($null -eq $ci) { Remove-Item Env:CI -ErrorAction SilentlyContinue } else { $env:CI = $ci }
    if ([System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($scratch)) -ne [System.IO.Path]::GetTempPath().TrimEnd('\', '/')) {
        throw 'Refusing to delete outside the temporary directory.'
    }
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
