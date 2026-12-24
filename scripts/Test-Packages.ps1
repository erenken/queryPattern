param(
    [Parameter(Mandatory)][string]$Version,
    [Parameter(Mandatory)][string]$Commit,
    [string]$PackageDirectory = 'artifacts/packages'
)

$ErrorActionPreference = 'Stop'
$packageId = 'myNOC.EntityFramework.Query'
$package = Join-Path $PackageDirectory "$packageId.$Version.nupkg"
$symbols = Join-Path $PackageDirectory "$packageId.$Version.snupkg"
$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
[System.IO.Directory]::CreateDirectory($scratch) | Out-Null
try {
    # Restore separately from the platform-specific GitVersion tool on clean SDKs.
    $tools = Join-Path $scratch 'tools'
    & dotnet tool install sourcelink --version 3.1.1 --tool-path $tools
    if ($LASTEXITCODE -ne 0) { throw 'Source Link installation failed.' }
    $sourceLink = Join-Path $tools 'sourcelink'
    [System.IO.Compression.ZipFile]::ExtractToDirectory((Resolve-Path $package), "$scratch/package")
    [System.IO.Compression.ZipFile]::ExtractToDirectory((Resolve-Path $symbols), "$scratch/symbols")
    [xml]$manifest = Get-Content "$scratch/package/$packageId.nuspec" -Raw
    $metadata = $manifest.package.metadata
    if ($metadata.version -cne $Version -or $metadata.repository.commit -cne $Commit) {
        throw 'Package version or repository commit does not match the build.'
    }
    if (Get-ChildItem "$scratch/package" -Recurse -Filter '*.pdb') {
        throw 'Portable PDBs must be in the symbol package, not the primary package.'
    }
    $frameworks = @('net10.0', 'net11.0')
    $assemblies = @(Get-ChildItem "$scratch/package/lib" -Recurse -Filter '*.dll')
    if ($assemblies.Count -ne $frameworks.Count) { throw 'Expected one packaged DLL per supported target framework.' }
    if (@($metadata.dependencies.group).Count -ne $frameworks.Count) { throw 'Expected one dependency group per supported target framework.' }
    $pdbs = @(Get-ChildItem "$scratch/symbols" -Recurse -Filter '*.pdb')
    if ($pdbs.Count -ne $frameworks.Count) { throw 'Expected one packaged PDB per target framework.' }
    foreach ($framework in $frameworks) {
        $dependencyGroup = @($metadata.dependencies.group | Where-Object { $_.targetFramework -eq $framework })
        $efDependency = @($dependencyGroup.dependency | Where-Object { $_.id -eq 'Microsoft.EntityFrameworkCore' })
        $efMajor = ($framework -replace '^net', '').Split('.')[0]
        if ($dependencyGroup.Count -ne 1 -or $efDependency.Count -ne 1 -or $efDependency[0].version -notmatch "^$efMajor\.") {
            throw "Expected an EF Core $efMajor dependency for $framework."
        }
        $assembly = "$scratch/package/lib/$framework/$packageId.dll"
        $pdb = "$scratch/symbols/lib/$framework/$packageId.pdb"
        if (!(Test-Path $assembly) -or !(Test-Path $pdb)) { throw "Missing DLL/PDB for $framework." }
        $assemblyStream = [System.IO.File]::OpenRead($assembly)
        $pdbStream = [System.IO.File]::OpenRead($pdb)
        $peReader = [System.Reflection.PortableExecutable.PEReader]::new($assemblyStream)
        $pdbProvider = [System.Reflection.Metadata.MetadataReaderProvider]::FromPortablePdbStream($pdbStream)
        try {
            $codeViewEntries = @($peReader.ReadDebugDirectory() | Where-Object { $_.Type -eq 'CodeView' })
            if ($codeViewEntries.Count -ne 1) { throw "Expected one CodeView entry for $framework." }
            $codeView = $peReader.ReadCodeViewDebugDirectoryData($codeViewEntries[0])
            $pdbId = $pdbProvider.GetMetadataReader().DebugMetadataHeader.Id
            $pdbGuid = [guid]::new([byte[]]$pdbId[0..15])
            if ($codeView.Guid -ne $pdbGuid -or $codeView.Age -ne 1) { throw "DLL/PDB identity mismatch for $framework." }
        } finally {
            $pdbProvider.Dispose()
            $peReader.Dispose()
            $pdbStream.Dispose()
            $assemblyStream.Dispose()
        }
        $assemblyVersion = [System.Reflection.AssemblyName]::GetAssemblyName($assembly).Version.ToString()
        $stableVersion = ($Version -split '-')[0]
        if ($assemblyVersion -ne "$stableVersion.0") { throw "Incorrect assembly version: $assemblyVersion" }
        $fileInfo = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($assembly)
        if ($fileInfo.FileVersion -ne "$stableVersion.0" -or !$fileInfo.ProductVersion.Contains($Commit)) {
            throw "File/informational version mismatch for $framework."
        }
        $json = & $sourceLink print-json $pdb
        if ($LASTEXITCODE -ne 0) { throw "Cannot read portable PDB for $framework." }
        $mapping = ($json -join "`n") | ConvertFrom-Json
        $urls = @($mapping.documents.PSObject.Properties.Value)
        $prefix = "https://raw.githubusercontent.com/erenken/queryPattern/$Commit/"
        if ($urls.Count -eq 0 -or @($urls | Where-Object { !$_.StartsWith($prefix, [System.StringComparison]::Ordinal) }).Count -gt 0) {
            throw "Source Link does not point exclusively to the exact build commit for $framework."
        }
        & $sourceLink test $pdb
        if ($LASTEXITCODE -ne 0) { throw "Source downloads/checksums failed for $framework." }
        Write-Host "Validated packaged DLL, portable PDB, versions and source checksums: $framework"
    }
} finally {
    if ([System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($scratch)) -ne [System.IO.Path]::GetTempPath().TrimEnd('\', '/')) {
        throw 'Refusing to delete outside the temporary directory.'
    }
    [System.IO.Directory]::Delete($scratch, $true)
}
