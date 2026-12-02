[CmdletBinding()]
param(
    [switch]$NoRestore,
    [string]$Destination
)

$ErrorActionPreference = 'Stop'
$repository = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
if ([string]::IsNullOrWhiteSpace($Destination)) {
    $Destination = Join-Path $repository 'tmp\DownKyi.Windows-win-x64.zip'
}
$Destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
$artifactParent = Split-Path -Parent $Destination
New-Item -ItemType Directory -Path $artifactParent -Force | Out-Null

$stageParent = Join-Path $repository 'tmp'
New-Item -ItemType Directory -Path $stageParent -Force | Out-Null
$stageParent = (Resolve-Path -LiteralPath $stageParent).Path
$stage = Join-Path $stageParent ('DownKyi.Windows-publish-' + [Guid]::NewGuid().ToString('N'))
$portable = Join-Path $stage 'DownKyi.Windows'
$archive = Join-Path $stage 'DownKyi.Windows-win-x64.zip'
New-Item -ItemType Directory -Path $portable -Force | Out-Null

try {
    $project = Join-Path $PSScriptRoot 'App\DownKyi.Windows.csproj'
    $publishArguments = @('publish', $project, '-c', 'Release', '-r', 'win-x64', '--self-contained', 'false', '-o', $portable)
    if ($NoRestore) { $publishArguments += '--no-restore' }
    & dotnet @publishArguments
    if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed with exit code $LASTEXITCODE." }

    Copy-Item -LiteralPath (Join-Path $repository 'LICENSE') -Destination (Join-Path $portable 'LICENSE.txt')
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'README.md') -Destination $portable
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::Open($archive, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($file in Get-ChildItem -LiteralPath $portable -Recurse -File) {
            $relative = $file.FullName.Substring($portable.Length + 1).Replace('\', '/')
            [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $zip, $file.FullName, ('DownKyi.Windows/' + $relative), [System.IO.Compression.CompressionLevel]::Optimal
            ) | Out-Null
        }
    }
    finally { $zip.Dispose() }
    Copy-Item -LiteralPath $archive -Destination $Destination -Force
    Write-Output $Destination
}
finally {
    if (Test-Path -LiteralPath $stage) {
        $resolved = (Resolve-Path -LiteralPath $stage).Path
        if ((Split-Path -Parent $resolved) -eq $stageParent -and (Split-Path -Leaf $resolved) -match '^DownKyi\.Windows-publish-[a-f0-9]{32}$') {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}
