param(
  [Parameter(Mandatory=$true)][string]$PublishDirectory,
  [Parameter(Mandatory=$true)][string]$RepositoryPath
)
$ErrorActionPreference='Stop'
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
  $previousErrorActionPreference=$ErrorActionPreference
  try {
    $ErrorActionPreference='Continue'
    $output=& $script:GitExecutable -C $RepositoryPath @GitArguments 2>&1
    $code=$LASTEXITCODE
  } finally {
    $ErrorActionPreference=$previousErrorActionPreference
  }
  if ($code -ne 0) { throw "git $($GitArguments -join ' ') failed (exit $code): $(($output | Out-String).Trim())" }
  return $output
}
try {
  $RepositoryPath=(Resolve-Path -LiteralPath $RepositoryPath).Path
  $PublishDirectory=(Resolve-Path -LiteralPath $PublishDirectory).Path
  $site=Join-Path $RepositoryPath 'site'
  $manifestPath=Join-Path $PublishDirectory 'PAP.application'
  $setupPath=Join-Path $PublishDirectory 'setup.exe'
  $appsSource=Join-Path $PublishDirectory 'Application Files'
  foreach ($path in @($manifestPath,$setupPath,$appsSource)) {
    if (-not (Test-Path -LiteralPath $path)) { throw "Missing ClickOnce output: $path" }
  }
  $branch=(Invoke-Git @('branch','--show-current') | Out-String).Trim()
  if ($branch -ne 'main') { throw "Switch the Smart-Warehouse clone to main; current branch is '$branch'." }
  $status=(Invoke-Git @('status','--porcelain','--untracked-files=all') | Out-String).Trim()
  if ($status) { throw "The Smart-Warehouse clone has local changes. Commit or discard them before publishing: $status" }
  Invoke-Git @('fetch','origin','main','--tags') | Out-Null
  $head=(Invoke-Git @('rev-parse','HEAD') | Out-String).Trim()
  $originHead=(Invoke-Git @('rev-parse','origin/main') | Out-String).Trim()
  $base=(Invoke-Git @('merge-base','HEAD','origin/main') | Out-String).Trim()
  if ($head -eq $base) {
    if ($head -ne $originHead) { Invoke-Git @('merge','--ff-only','origin/main') | Out-Null }
  } elseif ($originHead -ne $base) {
    throw 'Local main and GitHub main have diverged. No files were staged or pushed.'
  } else {
    $paths=@(Invoke-Git @('-c','core.quotepath=false','diff','--name-only','origin/main...HEAD'))
    if (@($paths | Where-Object { -not $_.StartsWith('site/') }).Count -gt 0) {
      throw 'Local commits include changes outside site/. No files were staged or pushed.'
    }
  }
  [xml]$manifest=Get-Content -LiteralPath $manifestPath -Raw
  $identity=$manifest.SelectSingleNode("//*[local-name()='assemblyIdentity'][@name='PAP.application']")
  if ($null -eq $identity) { throw 'Could not read the version in PAP.application.' }
  $version=$identity.GetAttribute('version')
  if ($version -notmatch '^\d+\.\d+\.\d+\.\d+$') { throw "Invalid ClickOnce version: $version" }
  $tag="v$version"
  $null=& $script:GitExecutable -C $RepositoryPath show-ref --verify --quiet "refs/tags/$tag"
  $tagCode=$LASTEXITCODE
  if ($tagCode -eq 0) { throw "Release $tag already exists. Increment the ClickOnce revision in Visual Studio and publish again." }
  if ($tagCode -ne 1) { throw "Could not check whether release $tag already exists." }
  if (-not (Test-Path -LiteralPath (Join-Path $site 'index.html'))) {
    throw 'site/index.html is missing; the Azure home page must be preserved.'
  }
  $folder='PAP_'+$version.Replace('.','_')
  $sourceVersion=Join-Path $appsSource $folder
  if (-not (Test-Path -LiteralPath (Join-Path $sourceVersion 'PAP.exe.manifest'))) {
    throw "Files for ClickOnce $version are missing: $sourceVersion"
  }
  $appsTarget=Join-Path $site 'Application Files'
  New-Item -ItemType Directory -Path $appsTarget -Force | Out-Null
  Get-ChildItem -LiteralPath $appsTarget -Directory -Filter 'PAP_*' -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -ne $folder } |
    Remove-Item -Recurse -Force
  Copy-Item -LiteralPath $manifestPath -Destination (Join-Path $site 'PAP.application') -Force
  Copy-Item -LiteralPath $setupPath -Destination (Join-Path $site 'setup.exe') -Force
  Copy-Item -LiteralPath $sourceVersion -Destination $appsTarget -Recurse -Force
  $siteHtml = @"
<!doctype html>
<html lang="pt-PT">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Smart Warehouse</title>
  <style>
    body { margin: 0; padding: 3rem 1.5rem; background: #f3f6fa; color: #172b4d; font: 16px/1.5 Segoe UI, Arial, sans-serif; }
    main { max-width: 720px; margin: auto; padding: 2rem; background: #fff; border: 1px solid #d7e0eb; border-radius: 12px; box-shadow: 0 8px 24px #172b4d14; }
    h1 { margin-top: 0; color: #145a86; }
    a { display: inline-block; margin: .4rem .5rem .4rem 0; padding: .7rem 1rem; border-radius: 7px; background: #0878d1; color: white; text-decoration: none; }
    a:hover { background: #075fa6; }
    .version { color: #52657d; }
  </style>
</head>
<body>
  <main>
    <h1>Smart Warehouse</h1>
    <p class="version">Vers&#227;o atual: $version</p>
    <p><a href="PAP.application">Instalar ou atualizar</a><a href="setup.exe" download>Descarregar instalador para Windows</a></p>
  </main>
</body>
</html>
"@
  Set-Content -LiteralPath (Join-Path $site 'index.html') -Value $siteHtml -Encoding utf8
  Set-Content -LiteralPath (Join-Path $site 'publish.htm') -Value $siteHtml -Encoding utf8
  Invoke-Git @('add','--','site') | Out-Null
  $staged=@(Invoke-Git @('-c','core.quotepath=false','diff','--cached','--name-only'))
  if ($staged.Count -eq 0) { Write-Host "No files changed for ClickOnce $version."; exit 0 }
  if (@($staged | Where-Object { -not $_.StartsWith('site/') }).Count -gt 0) {
    throw 'Staged changes contain files outside site/. Refusing to commit.'
  }
  Invoke-Git @('commit','-m',"Publish Smart Warehouse ClickOnce v$version") | Out-Null
  Invoke-Git @('push','origin','main') | Out-Null
  Write-Host "Published ClickOnce v$version to GitHub. Azure deploy runs first; after success, the Release is created with the versioned Smart Warehouse installer."
} catch {
  Write-Error $_.Exception.Message
  exit 1
}
