param(
  [Parameter(Mandatory=$true)][string]$ApplicationVersion,
  [Parameter(Mandatory=$true)][int]$CurrentRevision,
  [Parameter(Mandatory=$true)][string]$RepositoryPath
)

$ErrorActionPreference = 'Stop'

function Resolve-GitExecutable {
  $command = Get-Command git.exe -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($command -and $command.Source -and (Test-Path -LiteralPath $command.Source)) {
    return $command.Source
  }
  $candidates = @(
    (Join-Path $env:ProgramFiles 'Git\cmd\git.exe'),
    (Join-Path $env:ProgramFiles 'Git\bin\git.exe'),
    (Join-Path $env:LOCALAPPDATA 'Programs\Git\cmd\git.exe'),
    (Join-Path $env:LOCALAPPDATA 'Programs\Git\bin\git.exe')
  )
  $githubDesktopRoot = Join-Path $env:LOCALAPPDATA 'GitHubDesktop'
  if (Test-Path -LiteralPath $githubDesktopRoot) {
    $appDirs = Get-ChildItem -LiteralPath $githubDesktopRoot -Directory -Filter 'app-*' -ErrorAction SilentlyContinue | Sort-Object Name -Descending
    foreach ($appDir in $appDirs) {
      $candidate = Join-Path $appDir.FullName 'resources\app\git\cmd\git.exe'
      if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
  }
  foreach ($candidate in $candidates) {
    if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
  }
  throw 'Git was not found. Install Git for Windows or GitHub Desktop.'
}
$script:GitExecutable = Resolve-GitExecutable
function Invoke-Git([string[]]$GitArguments) {
  $previousErrorActionPreference = $ErrorActionPreference
  try {
    $ErrorActionPreference = 'Continue'
    $output = & $script:GitExecutable -C $RepositoryPath @GitArguments 2>&1
    $code = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $previousErrorActionPreference
  }
  if ($code -ne 0) {
    throw "git $($GitArguments -join ' ') failed (exit $code): $(($output | Out-String).Trim())"
  }
  return $output
}

try {
  $RepositoryPath = (Resolve-Path -LiteralPath $RepositoryPath).Path
  $versionTemplate = $ApplicationVersion -replace '(?i)%2a', '*'
  if ($versionTemplate -notmatch '^(?<base>\d+\.\d+\.\d+)\.(?<revision>\*|\d+)$') {
    throw "Expected an ApplicationVersion in major.minor.build.revision format: $ApplicationVersion"
  }
  $baseVersion = $Matches['base']
  $versionRevision = -1
  if ($Matches['revision'] -ne '*') {
    $versionRevision = [int]$Matches['revision']
  }
  $tagPattern = '^v' + [regex]::Escape($baseVersion) + '\.(\d+)$'

  $branch = (Invoke-Git @('branch', '--show-current') | Out-String).Trim()
  if ($branch -ne 'main') {
    throw "Switch the Smart-Warehouse clone to main; current branch is '$branch'."
  }
  Invoke-Git @('fetch', 'origin', 'main', '--tags') | Out-Null

  $usedRevisions = [System.Collections.Generic.List[int]]::new()
  foreach ($tag in (Invoke-Git @('tag', '--list', "v$baseVersion.*"))) {
    if ($tag -match $tagPattern) {
      $usedRevisions.Add([int]$Matches[1])
    }
  }

  $manifestExists = $true
  try {
    Invoke-Git @('cat-file', '-e', 'origin/main:site/PAP.application') | Out-Null
  } catch {
    $manifestExists = $false
  }
  if ($manifestExists) {
    $remoteManifestText = Invoke-Git @('show', 'origin/main:site/PAP.application') | Out-String
    [xml]$remoteManifest = $remoteManifestText
    $identity = $remoteManifest.SelectSingleNode("//*[local-name()='assemblyIdentity'][@name='PAP.application']")
    if ($null -ne $identity -and $identity.GetAttribute('version') -match ('^' + [regex]::Escape($baseVersion) + '\.(\d+)$')) {
      $usedRevisions.Add([int]$Matches[1])
    }
  }

  $highestUsedRevision = -1
  if ($usedRevisions.Count -gt 0) {
    $highestUsedRevision = ($usedRevisions | Measure-Object -Maximum).Maximum
  }
  $nextRevision = [Math]::Max([Math]::Max($CurrentRevision, $versionRevision), $highestUsedRevision + 1)
  if ($nextRevision -gt 65535) {
    throw "ClickOnce revision limit reached for $baseVersion."
  }

  Write-Output $nextRevision
} catch {
  [Console]::Error.WriteLine($_.Exception.Message)
  exit 1
}
