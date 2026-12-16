[CmdletBinding()]
param(
    [switch]$NoRestore,
    [string]$Verification
)

$ErrorActionPreference = 'Stop'
$repository = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$release = (New-Item -ItemType Directory -Path (Join-Path $repository 'release') -Force).FullName
$temp = (New-Item -ItemType Directory -Path (Join-Path $repository 'tmp') -Force).FullName
$project = Join-Path $PSScriptRoot 'App\DownKyi.Windows.csproj'
$projectInfo = [xml][IO.File]::ReadAllText($project)
$settings = $projectInfo.Project.PropertyGroup | Where-Object { $_.Version -and $_.DownKyiBuildNumber }
$version = [string]$settings.Version
$minimum = [int]$settings.DownKyiBuildNumber.InnerText
if ($version -notmatch '^\d+\.\d+\.\d+$' -or $minimum -lt 1) {
    throw 'The project must specify a three-part version and a positive Windows build number.'
}

$record = Join-Path $release 'BUILD_INFO.md'
$lockPath = Join-Path $temp 'windows-dev-publish.lock'
try {
    $lock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite,
        [IO.FileShare]::None)
}
catch [IO.IOException] {
    throw "Unable to acquire the Windows release lock at $lockPath. $($_.Exception.Message)"
}
$stage = Join-Path $temp ('windows-dev-publish-' + [Guid]::NewGuid().ToString('N'))
$recordTemp = Join-Path $release ('.build-info-' + [Guid]::NewGuid().ToString('N') + '.tmp')
try {
    $lines = [IO.File]::ReadAllLines($record)
    $separator = [Array]::IndexOf($lines, '| --- | --- | --- | --- | --- |')
    if ($separator -lt 0) { throw 'The release build table is missing from BUILD_INFO.md.' }

    # A committed package also reserves its number if the record update did not finish.
    $last = $minimum - 1
    foreach ($line in $lines) {
        if ($line -match '^\| Windows x64 Native AOT \| .*? \| `\d+\.\d+\.\d+ / (\d+) · ') {
            $last = [Math]::Max($last, [int]$Matches[1])
        }
    }
    foreach ($directory in Get-ChildItem -LiteralPath $release -Directory) {
        if ($directory.Name -match '^DownKyiNext\.Windows-\d+\.\d+\.\d+-(?:dev|beta|stable)-build(\d+)-win-x64$') {
            $last = [Math]::Max($last, [int]$Matches[1])
        }
    }
    $build = $last + 1
    $name = "DownKyiNext.Windows-$version-dev-build$build-win-x64"
    $destination = Join-Path $release $name
    if (Test-Path -LiteralPath $destination) { throw "Build $build already exists at $destination." }

    $publishArguments = @('publish', $project, '-c', 'Release', '-p:PublishProfile=NativeAot',
        '-p:DownKyiBuildChannel=dev', "-p:DownKyiBuildNumber=$build",
        '--artifacts-path', (Join-Path $temp 'windows-aot-build'), '-o', $stage)
    if ($NoRestore) { $publishArguments += '--no-restore' }
    & dotnet @publishArguments
    if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed with exit code $LASTEXITCODE." }
    foreach ($file in 'DownKyi.Windows.exe', 'DownKyi.Windows.pri', 'App.xbf', 'README.md', 'LICENSE.txt') {
        $path = Join-Path $stage $file
        if (!(Test-Path -LiteralPath $path -PathType Leaf) -or (Get-Item -LiteralPath $path).Length -eq 0) {
            throw "The Windows package is missing $file."
        }
    }

    $source = "同步工作区（$(Get-Date -Format yyyy-MM-dd)），Git 提交号未记录"
    if ((Test-Path -LiteralPath (Join-Path $repository '.git')) -and (Get-Command git -ErrorAction SilentlyContinue)) {
        $revision = & git -C $repository rev-parse --short HEAD
        if ($LASTEXITCODE -eq 0 -and $revision) {
            $source = "提交 $revision"
            $changes = & git -C $repository status --porcelain
            if ($LASTEXITCODE -eq 0 -and $changes) { $source += '，含工作区改动' }
        }
    }
    $details = 'x64 Native AOT 编译通过，成品文件已核对。'
    if (![string]::IsNullOrWhiteSpace($Verification)) {
        $details += $Verification.Trim() -replace '[\r\n|]+', ' '
    }
    $row = '| Windows x64 Native AOT | [{0}/]({0}/) | `{1} / {2} · Dev` | {3} | {4} |' -f $name, $version, $build, $source, $details
    $updated = @($lines[0..$separator]) + $row + @($lines[($separator + 1)..($lines.Length - 1)])
    [IO.File]::WriteAllLines($recordTemp, $updated)
    $resolvedStage = (Resolve-Path -LiteralPath $stage).Path
    if ((Split-Path -Parent $resolvedStage) -ne $temp -or (Split-Path -Parent $destination) -ne $release) {
        throw 'Unexpected Windows release paths.'
    }
    Move-Item -LiteralPath $resolvedStage -Destination $destination
    [IO.File]::Replace($recordTemp, $record, [NullString]::Value)
    Write-Output $destination
}
finally {
    try {
        if (Test-Path -LiteralPath $recordTemp) { Remove-Item -LiteralPath $recordTemp }
        if (Test-Path -LiteralPath $stage) {
            $resolved = (Resolve-Path -LiteralPath $stage).Path
            if ((Split-Path -Parent $resolved) -eq $temp -and
                (Split-Path -Leaf $resolved) -match '^windows-dev-publish-[a-f0-9]{32}$') {
                Remove-Item -LiteralPath $resolved -Recurse -Force
            }
        }
    }
    finally {
        $lock.Dispose()
    }
}
