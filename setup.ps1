<#
Routes Claude Code and/or Codex on this Windows PC through the Traceforce test AI gateway
(Apigee + Traceforce guardrail). For evaluation only, not the final product setup.
Works the same with or without Traceforce Scout on the PC.

  powershell -ExecutionPolicy Bypass -File .\setup.ps1 install [-ClaudeOnly | -CodexOnly] [-KeyStdin] [-SkipTest]
  powershell -ExecutionPolicy Bypass -File .\setup.ps1 test [-ClaudeOnly | -CodexOnly]
  powershell -ExecutionPolicy Bypass -File .\setup.ps1 status
  powershell -ExecutionPolicy Bypass -File .\setup.ps1 uninstall

install sets up every tool it finds (Claude Code, Codex), unless -ClaudeOnly or -CodexOnly is given.
What it changes, and nothing else:
  - %LOCALAPPDATA%\TraceforceGateway\: the gateway key, encrypted with Windows DPAPI so only
    your Windows account can read it, and get-key.ps1, which Claude Code and Codex run to read it.
  - Claude Code: %USERPROFILE%\.claude\settings.json (or $env:CLAUDE_CONFIG_DIR\settings.json):
    env.ANTHROPIC_BASE_URL and apiKeyHelper. Other settings are kept.
  - Codex: %USERPROFILE%\.codex\config.toml (or $env:CODEX_HOME\config.toml): a top-level
    model_provider line and a [model_providers.traceforce] table, each between
    "# >>> Traceforce AI Gateway" marker lines. An existing top-level model_provider line is
    commented out; uninstall restores it.
  - Claude Desktop (Code tab): writes traceforce-claude-desktop.json next to this script (or in
    the current folder) for you to import in the app. The app's own files are never touched.
    The file holds no key: the app runs get-key.ps1 to read it.
  A timestamped backup of each file is written before it changes.
It never touches Claude Code's or Codex's managed settings, which Traceforce Scout owns.
The key is never written to disk in plain text and never passed on a command line.
Runs on Windows PowerShell 5.1 and PowerShell 7.
#>
[CmdletBinding()]
param(
  [Parameter(Position = 0)][string]$Command = 'help',
  [switch]$KeyStdin,
  [switch]$SkipTest,
  [switch]$ClaudeOnly,
  [switch]$CodexOnly
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$GatewayUrl = if ($env:TF_GATEWAY_URL) { $env:TF_GATEWAY_URL } else { 'https://34-160-202-203.nip.io/anthropic' } # Claude Code gateway
$CodexUrl   = if ($env:TF_CODEX_GATEWAY_URL) { $env:TF_CODEX_GATEWAY_URL } else { 'https://34-160-202-203.nip.io/openai/v1' } # Codex gateway
$TestModel  = if ($env:TF_TEST_MODEL) { $env:TF_TEST_MODEL } else { 'claude-haiku-5-5' }
$CodexTestModel = if ($env:TF_CODEX_TEST_MODEL) { $env:TF_CODEX_TEST_MODEL } else { 'gpt-6-luna' } # verified on the gateway 2026-12-17
$ConfigDir  = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
$Settings   = Join-Path $ConfigDir 'settings.json'
$ProgFiles  = if ($env:ProgramFiles) { $env:ProgramFiles } else { '/nonexistent' }
$Managed    = Join-Path $ProgFiles 'ClaudeCode\managed-settings.json'
$CodexDir   = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$CodexCfg   = Join-Path $CodexDir 'config.toml'
$LocalData  = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path $HOME '.local/share' }
$StoreDir   = Join-Path $LocalData 'TraceforceGateway'
$KeyFile    = Join-Path $StoreDir 'gateway.key'
$HelperFile = Join-Path $StoreDir 'get-key.ps1'
# Forward slashes and quotes work whether Claude Code runs the helper through cmd.exe or Git Bash.
$Helper     = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + ($HelperFile -replace '\\', '/') + '"'
# Codex runs its auth command directly (no shell), so it gets the full path and an argument list.
$PowerShellExe = if ($env:SystemRoot) { Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe' } else { 'powershell.exe' }
$DesktopName = 'traceforce-claude-desktop.json'
$Desktop3pLib = Join-Path $LocalData 'Claude-3p\configLibrary'   # the app's own; never touched
$ScriptDir  = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$Utf8NoBom  = New-Object System.Text.UTF8Encoding($false)
$Utf8Bom    = New-Object System.Text.UTF8Encoding($true)

function Fail([string]$m) { [Console]::Error.WriteLine("ERROR: $m"); exit 1 }
function Err([string]$m)  { [Console]::Error.WriteLine("ERROR: $m") }
function Warn([string]$m) { [Console]::Error.WriteLine("WARNING: $m") }
function Info([string]$m) { Write-Host $m }

# Test seam: lets the logic run off Windows (no DPAPI there). Not for real use.
$PlainStore = ($env:TF_TEST_PLAINSTORE -eq '1')
$OnWindows  = ($env:OS -eq 'Windows_NT')
if (-not $OnWindows -and -not $PlainStore) { Fail 'this script is for Windows. On a Mac use setup.sh.' }
# See get-key.ps1 below: the module path may belong to another PowerShell version.
if ($OnWindows) { Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Security') -ErrorAction SilentlyContinue }

function Backup-File([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return }
  $b = "$path.bak-" + (Get-Date -Format 'yyyyMMddHHmmss')
  $n = 1; $base = $b
  while (Test-Path -LiteralPath $b) { $b = "$base-$n"; $n++ }   # never overwrite an earlier backup
  Copy-Item -LiteralPath $path -Destination $b
  Info "Backed up $path to $b"
}

# ---- settings.json ------------------------------------------------------------
function Read-Json([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return [pscustomobject]@{} }
  $raw = [IO.File]::ReadAllText($path)
  if (-not $raw.Trim()) { return [pscustomobject]@{} }
  try { return ($raw | ConvertFrom-Json) } catch { Fail "$path is not valid JSON. Fix it, then run again." }
}
function Write-Json([string]$path, $obj) {
  $text = ($obj | ConvertTo-Json -Depth 100) + "`n"
  $tmp = "$path.tmp"
  [IO.File]::WriteAllText($tmp, $text, $Utf8NoBom)   # no BOM: Claude Code reads plain UTF-8
  Move-Item -LiteralPath $tmp -Destination $path -Force
}
function Get-Prop($obj, [string]$name) {
  if ($null -eq $obj -or $obj -isnot [PSCustomObject]) { return $null }
  $p = $obj.PSObject.Properties[$name]
  if ($null -eq $p) { return $null }
  return $p.Value
}
function Set-Prop($obj, [string]$name, $value) {
  if ($obj.PSObject.Properties[$name]) { $obj.$name = $value }
  else { $obj | Add-Member -NotePropertyName $name -NotePropertyValue $value }
}
function Get-Setting([string]$path, [string]$dotted) {
  $o = Read-Json $path
  foreach ($k in $dotted.Split('.')) { $o = Get-Prop $o $k }
  if ($null -eq $o) { return '' }
  return [string]$o
}

# ---- key store ----------------------------------------------------------------
function Save-Key([Security.SecureString]$secure) {
  New-Item -ItemType Directory -Force -Path $StoreDir | Out-Null
  if ($PlainStore) {
    $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
    [IO.File]::WriteAllText($KeyFile, $plain, $Utf8NoBom)
  } else {
    # DPAPI, current user: only this Windows account on this PC can decrypt it.
    [IO.File]::WriteAllText($KeyFile, (ConvertFrom-SecureString -SecureString $secure), $Utf8NoBom)
  }
  $helperBody = @'
# Prints the Traceforce gateway key for Claude Code's apiKeyHelper and Codex's auth command. Written by setup.ps1.
$ErrorActionPreference = 'Stop'
# Started from a PowerShell 7 terminal, Windows PowerShell inherits PowerShell 7's module path and
# cannot autoload ConvertTo-SecureString. Load it from this PowerShell's own folder.
Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Security') -ErrorAction SilentlyContinue
$f = Join-Path $PSScriptRoot 'gateway.key'
$s = ConvertTo-SecureString ([IO.File]::ReadAllText($f).Trim())
[Console]::Out.Write([Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)))
'@
  [IO.File]::WriteAllText($HelperFile, $helperBody, $Utf8NoBom)
}
function Read-Key {
  if (-not (Test-Path -LiteralPath $KeyFile)) { return '' }
  $raw = [IO.File]::ReadAllText($KeyFile).Trim()
  if ($PlainStore) { return $raw }
  try {
    $s = ConvertTo-SecureString $raw
    return [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s))
  } catch { return '' }
}
function Remove-KeyStore {
  if (Test-Path -LiteralPath $StoreDir) { Remove-Item -LiteralPath $StoreDir -Recurse -Force; return $true }
  return $false
}

# ---- tool detection -----------------------------------------------------------
function Test-ClaudeFound {
  if (Get-Command claude -ErrorAction SilentlyContinue) { return $true }
  if (Test-Path -LiteralPath (Join-Path $HOME '.local\bin\claude.exe')) { return $true }
  return (Test-Path -LiteralPath $ConfigDir)
}
function Get-CodexBin {   # a codex executable to test-load config.toml with, if any
  $c = Get-Command codex -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($c) { return $c.Source }
  return ''
}
function Test-CodexFound { return ((Get-CodexBin) -or (Test-Path -LiteralPath $CodexDir)) }

# ---- Claude Code --------------------------------------------------------------
function Test-Conflicts {
  foreach ($v in 'ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_BASE_URL') {
    if ([Environment]::GetEnvironmentVariable($v)) { Warn "$v is set in your environment and overrides this setup. Remove it (System Properties > Environment Variables), then open a new terminal." }
  }
  foreach ($v in 'ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN') {
    if (Get-Setting $Settings "env.$v") { Warn "$Settings sets env.$v, which overrides the gateway key. Remove it." }
  }
  if (Test-Path -LiteralPath $Managed) {
    $m = ''
    try { $m = Get-Setting $Managed 'env.ANTHROPIC_BASE_URL' } catch { }
    if ($m) { Warn "Claude Code managed settings set ANTHROPIC_BASE_URL=$m, which overrides this setup." }
  }
}

function Invoke-ClaudePrecheck {
  New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null
  $null = Read-Json $Settings   # fails early on invalid JSON
  Test-Conflicts
}

function Invoke-ClaudeConfigure {
  Backup-File $Settings
  $s = Read-Json $Settings
  $env_ = Get-Prop $s 'env'
  if ($null -eq $env_ -or $env_ -isnot [PSCustomObject]) { $env_ = [pscustomobject]@{}; Set-Prop $s 'env' $env_ }
  $old = Get-Prop $env_ 'ANTHROPIC_BASE_URL'
  if ($old -and $old -ne $GatewayUrl) { Warn "replacing env.ANTHROPIC_BASE_URL=$old" }
  $old = Get-Prop $s 'apiKeyHelper'
  if ($old -and $old -ne $Helper) { Warn "replacing apiKeyHelper=$old" }
  Set-Prop $env_ 'ANTHROPIC_BASE_URL' $GatewayUrl
  Set-Prop $s 'apiKeyHelper' $Helper
  Write-Json $Settings $s
  Info "Updated $Settings (env.ANTHROPIC_BASE_URL, apiKeyHelper)."
}

function Invoke-ClaudeUnconfigure {
  if (-not (Test-Path -LiteralPath $Settings)) { return }
  Backup-File $Settings
  $s = Read-Json $Settings
  $owned = ((Get-Prop $s 'apiKeyHelper') -eq $Helper)
  if ($owned) { $s.PSObject.Properties.Remove('apiKeyHelper'); Info "Removed apiKeyHelper from $Settings." }
  $env_ = Get-Prop $s 'env'
  $cur = Get-Prop $env_ 'ANTHROPIC_BASE_URL'
  if ($cur -and ($owned -or $cur -eq $GatewayUrl)) {
    $env_.PSObject.Properties.Remove('ANTHROPIC_BASE_URL'); Info "Removed env.ANTHROPIC_BASE_URL from $Settings."
    if (@($env_.PSObject.Properties).Count -eq 0) { $s.PSObject.Properties.Remove('env') }
  }
  Write-Json $Settings $s
}

# ---- Claude Desktop (Code tab) -------------------------------------------------
# Desktop ignores settings.json. It takes a gateway only from its own third-party configuration,
# which the user imports in the app's window. This writes that file (flat JSON keys, the format of
# the app's "JSON config" export). No key goes in it: the app runs get-key.ps1 to read it.
function Test-DesktopFound {
  if ($env:TF_DESKTOP_APP) { return (Test-Path -LiteralPath $env:TF_DESKTOP_APP) }   # override only for testing
  if (Test-Path -LiteralPath (Join-Path $LocalData 'AnthropicClaude')) { return $true }
  if ($OnWindows) {   # Microsoft Store install
    try { if (Get-AppxPackage -Name '*Claude*' -ErrorAction Stop | Select-Object -First 1) { return $true } } catch { }
  }
  return $false
}
function Get-DesktopJsonPath {   # TF_DESKTOP_JSON, else next to the script, else the current folder
  if ($env:TF_DESKTOP_JSON) { return $env:TF_DESKTOP_JSON }
  $p = Join-Path $ScriptDir $DesktopName
  $probe = Join-Path $ScriptDir ('.tf-write-test-' + [guid]::NewGuid().ToString('N'))
  try { [IO.File]::WriteAllText($probe, ''); Remove-Item -LiteralPath $probe -Force; return $p }
  catch { return (Join-Path (Get-Location).Path $DesktopName) }
}
$script:DesktopFile = ''
function Invoke-DesktopConfigure {
  $f = Get-DesktopJsonPath
  $helperPath = [IO.Path]::GetFullPath($HelperFile)
  $cfg = [ordered]@{
    inferenceProvider               = 'gateway'
    inferenceGatewayBaseUrl         = $GatewayUrl
    inferenceGatewayAuthScheme      = 'x-api-key'
    inferenceCredentialKind         = 'helper-script'
    inferenceCredentialHelper       = $helperPath
    inferenceCredentialHelperWindows = $helperPath
    inferenceCredentialHelperTtlSec = 3600
  }
  [IO.File]::WriteAllText($f, (($cfg | ConvertTo-Json -Depth 5) + "`n"), $Utf8NoBom)
  $script:DesktopFile = $f
  Info "Wrote $f (for Claude Desktop; it holds no key)."
}
function Show-DesktopSteps {
  Info '  Claude Desktop (Code tab): it does not read the settings above. Set it up once in the app:'
  Info '    1. In Claude Desktop, open the menu at the top left, then Help > Troubleshooting > Enable Developer Mode.'
  Info '    2. Open Developer > Configure Third-Party Inference...'
  Info '    3. At the top right, open the configuration menu and choose Import configuration... Pick this file:'
  Info "         $($script:DesktopFile)"
  Info '    4. Click Apply Changes, then Save & Restart (or Relaunch now).'
  Info '    5. When the app opens again, choose the third-party (gateway) option to sign in.'
}
function Invoke-DesktopUnconfigure {
  $removed = $false
  foreach ($f in @($env:TF_DESKTOP_JSON, (Join-Path $ScriptDir $DesktopName), (Join-Path (Get-Location).Path $DesktopName))) {
    if (-not $f -or -not (Test-Path -LiteralPath $f)) { continue }
    Remove-Item -LiteralPath $f -Force; $removed = $true; Info "Deleted $f."
  }
  if ((Test-DesktopFound) -or $removed) {
    Info 'Claude Desktop: if you imported the Traceforce configuration, switch the app back in one of two ways:'
    Info '  - Sign out, then choose the Anthropic (Claude account) sign-in.'
    Info '  - Or quit Claude Desktop, then move this folder somewhere else and reopen the app:'
    Info "      $Desktop3pLib"
  }
}

# ---- Codex config.toml --------------------------------------------------------
# Edited as text between marker lines, so no TOML library is needed:
#   - the top-level model_provider block goes at line 1 (always top-level in TOML);
#   - the provider tables block goes at the end of the file (always after every top-level key);
#   - an existing top-level model_provider line gets the $Disabled prefix (uninstall removes it).
# Removal drops only the lines this script wrote, so keys or tables Codex itself later adds
# between the markers survive. Install = remove, then add, so running it twice changes nothing.
# Line endings (CRLF or LF), a UTF-8 BOM and a missing final newline are all preserved.
$Disabled = '# [disabled by Traceforce AI Gateway setup] '
$TopStart = '^# >>> Traceforce AI Gateway: model_provider'
$TopEnd   = '^# <<< Traceforce AI Gateway: model_provider'
$TabStart = '^# >>> Traceforce AI Gateway: provider'
$TabEnd   = '^# <<< Traceforce AI Gateway: provider'
$OurMp    = '^model_provider = "traceforce"\r?$'
$HeaderRe = '^[ \t]*\['
$OurHeaderRe = '^[ \t]*\[[ \t]*model_providers[ \t]*\.[ \t]*"?traceforce"?[ \t]*(\.[ \t]*"?auth"?[ \t]*)?\]'
$TopMpRe  = '^[ \t]*model_provider[ \t]*='

function ConvertTo-TomlString([string]$s) { return '"' + ($s -replace '\\', '\\' -replace '"', '\"') + '"' }
function Get-CodexTopBlock {
  return @('# >>> Traceforce AI Gateway: model_provider (managed by setup.ps1) >>>',
           'model_provider = "traceforce"',
           '# <<< Traceforce AI Gateway: model_provider <<<')
}
function Get-CodexTablesBlock {
  $argList = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $HelperFile) | ForEach-Object { ConvertTo-TomlString $_ }
  return @('# >>> Traceforce AI Gateway: provider (managed by setup.ps1) >>>',
           '[model_providers.traceforce]',
           'name = "Traceforce AI Gateway"',
           ('base_url = ' + (ConvertTo-TomlString $CodexUrl)),
           'wire_api = "responses"',
           '',
           '[model_providers.traceforce.auth]',
           ('command = ' + (ConvertTo-TomlString $PowerShellExe)),
           ('args = [' + ($argList -join ', ') + ']'),
           'timeout_ms = 15000',   # Windows PowerShell can take several seconds to start cold
           'refresh_interval_ms = 0',
           '# <<< Traceforce AI Gateway: provider <<<')
}

# Lines keep any trailing CR, so CRLF files round-trip exactly.
function Split-TomlLines([string]$text) {
  if ($text.Length -eq 0) { return @{ Lines = @(); Final = $true } }
  $final = $text.EndsWith("`n")
  if ($final) { $text = $text.Substring(0, $text.Length - 1) }
  return @{ Lines = @($text.Split([char]10)); Final = $final }
}
function Join-TomlLines($lines, [bool]$final) {
  if (@($lines).Count -eq 0) { return '' }
  $t = [string]::Join("`n", [string[]]@($lines))
  if ($final) { $t += "`n" }
  return $t
}

function Remove-TfToml([string]$text) {
  $d = Split-TomlLines $text
  $changed = $false; $t = $false
  foreach ($l in $d.Lines) {
    if ($l -cmatch $TopStart) { $t = $true; continue }
    if ($l -cmatch $TopEnd) { $t = $false; continue }
    if ($t -and $l -cmatch $TopMpRe -and $l -cnotmatch $OurMp) { $changed = $true }
  }
  $out = New-Object System.Collections.Generic.List[string]
  $inTop = $false; $inTab = $false; $keep = $false
  foreach ($l in $d.Lines) {
    if ($l -cmatch $TopStart) { $inTop = $true; continue }
    if ($l -cmatch $TopEnd) { $inTop = $false; continue }
    if ($inTop) { if ($l -cnotmatch $OurMp) { $out.Add($l) }; continue }
    if ($l -cmatch $TabStart) { $inTab = $true; $keep = $false; continue }
    if ($l -cmatch $TabEnd) { $inTab = $false; continue }
    if ($inTab) {
      if ($l -cmatch $HeaderRe) { $keep = ($l -cnotmatch $OurHeaderRe) }
      if ($keep) { $out.Add($l) }
      continue
    }
    if ($l.StartsWith($Disabled, [StringComparison]::Ordinal) -and -not $changed) { $out.Add($l.Substring($Disabled.Length)); continue }
    $out.Add($l)
  }
  return (Join-TomlLines $out $d.Final)
}

function Add-TfToml([string]$text) {   # $text must already have gone through Remove-TfToml
  $d = Split-TomlLines $text
  $cr = ''
  if ($text.Contains("`r`n")) { $cr = "`r" }   # match the file's line endings
  $out = New-Object System.Collections.Generic.List[string]
  foreach ($l in Get-CodexTopBlock) { $out.Add($l + $cr) }
  $seen = $false
  foreach ($l in $d.Lines) {
    if (-not $seen -and $l -cmatch $HeaderRe) { $seen = $true }
    if (-not $seen -and $l -cmatch $TopMpRe) { $out.Add($Disabled + $l) } else { $out.Add($l) }
  }
  foreach ($l in Get-CodexTablesBlock) { $out.Add($l + $cr) }
  return (Join-TomlLines $out $d.Final)
}

function Read-TextFile([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return @{ Exists = $false; Text = ''; Bom = $false } }
  $b = [IO.File]::ReadAllBytes($path)
  $bom = ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
  $off = 0; if ($bom) { $off = 3 }
  return @{ Exists = $true; Text = $Utf8NoBom.GetString($b, $off, $b.Length - $off); Bom = $bom }
}
function Write-TextFile([string]$path, [string]$text, [bool]$bom) {
  $enc = $Utf8NoBom; if ($bom) { $enc = $Utf8Bom }
  $tmp = "$path.tf-tmp"
  [IO.File]::WriteAllText($tmp, $text, $enc)
  Move-Item -LiteralPath $tmp -Destination $path -Force
}

# Loads a candidate config.toml with the real Codex binary in a throwaway CODEX_HOME.
# Returns 0 if Codex accepts it, 1 if not ($script:CodexErr holds the error), 2 if it can't be checked
# (no Codex binary, or one that fails even with an empty config, so a failure would prove nothing).
$script:CodexErr = ''
$script:CodexBaseline = ''
function Test-CodexConfig([string]$text, [bool]$bom) {
  $bin = Get-CodexBin
  if (-not $bin) { return 2 }
  if (-not $script:CodexBaseline) {
    $script:CodexBaseline = 'checking'
    if ((Test-CodexConfig '' $false) -eq 0) { $script:CodexBaseline = 'ok' }
    else { $script:CodexBaseline = 'broken'; Warn "$bin fails even with an empty config, so config.toml can't be test-loaded with it." }
  }
  if ($script:CodexBaseline -eq 'broken') { return 2 }
  $dir = Join-Path ([IO.Path]::GetTempPath()) ('tf-codex-' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $dir | Out-Null
  $oldHome = $env:CODEX_HOME; $oldEap = $ErrorActionPreference
  try {
    Write-TextFile (Join-Path $dir 'config.toml') $text $bom
    $env:CODEX_HOME = $dir
    $ErrorActionPreference = 'Continue'   # Windows PowerShell 5.1 turns native stderr into errors
    $out = & $bin features list 2>&1 | ForEach-Object { "$_" }
    $rc = $LASTEXITCODE
    $script:CodexErr = (@($out) | Where-Object { $_ -match 'rror|aused by|line \d' }) -join "`n"
    if ($rc -eq 0) { return 0 }
    if (-not $script:CodexErr) { $script:CodexErr = (@($out) | Select-Object -Last 10) -join "`n" }
    return 1
  } finally {
    $ErrorActionPreference = $oldEap
    $env:CODEX_HOME = $oldHome
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
  }
}
function Show-CodexErr { foreach ($l in ($script:CodexErr -split "`n")) { [Console]::Error.WriteLine("    $l") } }

# Builds the new config.toml text. A config Codex can't load aborts here, before anything is written.
$script:CodexValidated = $false
function Get-CodexCandidate {
  $f = Read-TextFile $CodexCfg
  if ($f.Exists -and (Test-CodexConfig $f.Text $f.Bom) -eq 1) {
    $hint = ''; if (-not $ClaudeOnly -and -not $CodexOnly) { $hint = ' Or set up only Claude Code: setup.ps1 install -ClaudeOnly' }
    Show-CodexErr; Fail "Codex cannot load $CodexCfg (error above). Fix it, then run again.$hint"
  }
  $stripped = Remove-TfToml $f.Text
  if ($stripped -cmatch '(?m)^[ \t]*(\[+[ \t]*)?model_providers[ \t]*\.[ \t]*"?traceforce"?([ \t]|\.|\]|=)') {
    Fail "$CodexCfg already defines a model provider named `"traceforce`" outside this script's markers. Remove it, then run again."
  }
  $new = Add-TfToml $stripped
  $rc = Test-CodexConfig $new $f.Bom
  if ($rc -eq 1) { Show-CodexErr; Fail "the new $CodexCfg would not load in Codex (error above). Nothing was changed." }
  $script:CodexValidated = ($rc -eq 0)
  return @{ Old = $f; New = $new }
}

function Invoke-CodexConfigure {
  New-Item -ItemType Directory -Force -Path $CodexDir | Out-Null
  $c = Get-CodexCandidate
  if ($c.Old.Exists -and $c.Old.Text -ceq $c.New) {
    Info "$CodexCfg already points Codex at the gateway. No change."
  } else {
    Backup-File $CodexCfg
    Write-TextFile $CodexCfg $c.New $c.Old.Bom
    Info "Updated $CodexCfg (model_provider = `"traceforce`", [model_providers.traceforce])."
  }
  if ($c.New.Contains($Disabled)) { Info '  Your previous top-level model_provider line is commented out. uninstall restores it.' }
  if ($script:CodexValidated) { Info '  Checked: Codex loads the new config without errors.' }
  else { Warn 'no working codex command found on PATH, so the new config.toml was not test-loaded. A backup is next to it.' }
  Test-CodexConflicts
}

function Invoke-CodexUnconfigure {
  $f = Read-TextFile $CodexCfg
  if (-not $f.Exists) { return }
  $stripped = Remove-TfToml $f.Text
  if ($stripped -ceq $f.Text) { return }
  if ((Test-CodexConfig $stripped $f.Bom) -eq 1) {
    Show-CodexErr
    Fail "removing the Traceforce blocks from $CodexCfg would leave a config Codex can't load (error above). Nothing was changed; edit the file by hand."
  }
  Backup-File $CodexCfg
  if ($stripped.Length -gt 0) { Write-TextFile $CodexCfg $stripped $f.Bom } else { Remove-Item -LiteralPath $CodexCfg -Force }
  Info "Removed the Traceforce blocks from $CodexCfg and restored any model_provider line it had disabled."
}

function Get-TomlTopValue([string]$text, [string]$key) {   # top-level key, only above the first [table]
  foreach ($l in (Split-TomlLines $text).Lines) {
    if ($l -cmatch $HeaderRe) { break }
    if ($l -cmatch ('^[ \t]*' + [regex]::Escape($key) + '[ \t]*=[ \t]*(.*?)[ \t]*(#.*)?\r?$')) { return ($Matches[1] -replace '^["'']|["'']$', '') }
  }
  return ''
}
function Get-CodexBlockUrl {
  $f = Read-TextFile $CodexCfg
  $in = $false
  foreach ($l in (Split-TomlLines $f.Text).Lines) {
    if ($l -cmatch $TabStart) { $in = $true; continue }
    if ($l -cmatch $TabEnd) { $in = $false }
    if ($in -and $l -cmatch '^base_url[ \t]*=[ \t]*"([^"]*)"') { return $Matches[1] }
  }
  return ''
}
function Test-CodexConflicts {
  $p = Get-TomlTopValue (Read-TextFile $CodexCfg).Text 'profile'
  if ($p) { Warn "$CodexCfg makes `"$p`" the default profile. If [profiles.$p] sets model_provider, it overrides the gateway." }
  $pd = if ($env:ProgramData) { $env:ProgramData } else { '/nonexistent' }
  foreach ($dir in @((Join-Path $pd 'OpenAI\Codex'), (Join-Path $pd 'Codex'))) {   # managed config, read only
    if (-not (Test-Path -LiteralPath $dir)) { continue }
    foreach ($f in Get-ChildItem -LiteralPath $dir -Filter '*.toml' -ErrorAction SilentlyContinue) {
      if ((Read-TextFile $f.FullName).Text -cmatch '(?m)^[ \t]*model_provider[ \t]*=') { Warn "$($f.FullName) (managed) sets model_provider, which may override this setup." }
    }
  }
}

# ---- gateway tests --------------------------------------------------------------
function Send-Request([string]$kind, [string]$url, [string]$key, [string]$body) {
  # HttpClient returns 4xx without throwing on both PowerShell 5.1 and 7.
  Add-Type -AssemblyName System.Net.Http
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  $client = New-Object System.Net.Http.HttpClient
  $client.Timeout = [TimeSpan]::FromSeconds(120)
  try {
    if ($kind -eq 'codex') {
      $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Post, "$url/responses")
      $req.Headers.Authorization = New-Object System.Net.Http.Headers.AuthenticationHeaderValue('Bearer', $key)
    } else {
      $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Post, "$url/v1/messages")
      $req.Headers.Add('x-api-key', $key)
      $req.Headers.Add('anthropic-version', '2023-06-01')
    }
    $req.Content = New-Object System.Net.Http.StringContent($body, [Text.Encoding]::UTF8, 'application/json')
    $resp = $client.SendAsync($req).GetAwaiter().GetResult()
    return @{ Code = [int]$resp.StatusCode; Body = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult() }
  } catch {
    return @{ Code = 0; Body = $_.Exception.Message }
  } finally { $client.Dispose() }
}
function Get-Message([string]$body) {   # Anthropic, OpenAI or Apigee error body
  try { $j = $body | ConvertFrom-Json } catch { return $body }
  $e = Get-Prop $j 'error'
  $m = Get-Prop $e 'message'
  if (-not $m -and $e -is [string]) { $m = $e }
  if (-not $m) { $m = Get-Prop $j 'message' }
  if (-not $m) { $m = Get-Prop (Get-Prop $j 'fault') 'faultstring' }
  if (-not $m) { return '' }
  return [string]$m
}
function Test-HasErrorBody([string]$body) {
  try { return ($null -ne (Get-Prop ($body | ConvertFrom-Json) 'error')) } catch { return $false }
}
function New-FakeAwsKey {
  $chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'.ToCharArray()
  return 'AKIA' + (-join (1..16 | ForEach-Object { $chars | Get-Random }))
}
$BlockMark = '[Traceforce - Blocked]'
function Test-Block([string]$label, $r) {
  $msg = Get-Message $r.Body
  switch ($r.Code) {
    400 { if ($msg.Contains($BlockMark)) { Info ('  PASS  blocked by the Traceforce guardrail: ' + $msg) }
          else { Warn "${label}: HTTP 400, but not from the Traceforce guardrail: $msg" } }
    200 { Warn "${label}: the fake key was NOT blocked. Tell Traceforce: the test policy may be off." }
    0   { Warn "${label}: could not reach the gateway for the block test." }
    default { Warn "${label}: unexpected HTTP $($r.Code): $msg" }
  }
}

$script:Failed = $false; $script:ClaudeResult = 'not tested'; $script:CodexResult = 'not tested'

function Test-Claude {
  $script:ClaudeResult = 'FAIL'
  $url = Get-Setting $Settings 'env.ANTHROPIC_BASE_URL'
  if (-not $url) { Err "Claude Code: no gateway URL in $Settings. Run install first."; $script:Failed = $true; return }
  $key = Read-Key
  if (-not $key) { Err 'no gateway key saved for this Windows account. Run install first.'; $script:Failed = $true; return }

  Info "Claude Code test 1/2: a normal prompt through $url"
  $body = @{ model = $TestModel; max_tokens = 5; messages = @(@{ role = 'user'; content = 'Reply with OK' }) } | ConvertTo-Json -Depth 5
  $r = Send-Request 'claude' $url $key $body
  switch ($r.Code) {
    200 { Info '  PASS  the gateway answered (HTTP 200)' }
    401 { Err 'Claude Code: the gateway rejected the key (HTTP 401). Check the key, then run install again.' }
    403 { Err ('Claude Code: the gateway refused the request (HTTP 403): ' + (Get-Message $r.Body)) }
    0   { Err ("Claude Code: could not reach $url. Check your network or VPN. " + $r.Body) }
    default { Err ("Claude Code: unexpected HTTP $($r.Code): " + (Get-Message $r.Body)) }
  }
  if ($r.Code -ne 200) { $script:Failed = $true; return }
  $script:ClaudeResult = 'PASS'

  Info 'Claude Code test 2/2: a prompt holding a fake AWS access key (made up just now, not a real credential)'
  $body = @{ model = $TestModel; max_tokens = 5; messages = @(@{ role = 'user'; content = ('use access key ' + (New-FakeAwsKey) + ' for the deploy') }) } | ConvertTo-Json -Depth 5
  Test-Block 'Claude Code' (Send-Request 'claude' $url $key $body)
}

function Test-Codex {
  $script:CodexResult = 'FAIL'
  $url = Get-CodexBlockUrl
  if (-not $url) { Err "Codex: $CodexCfg is not set up by this script. Run install first."; $script:Failed = $true; return }
  $key = Read-Key
  if (-not $key) { Err 'no gateway key saved for this Windows account. Run install first.'; $script:Failed = $true; return }

  Info "Codex test 1/2: a normal prompt through $url (model $CodexTestModel)"
  $body = @{ model = $CodexTestModel; input = 'Reply with OK'; max_output_tokens = 16; store = $false } | ConvertTo-Json -Depth 5
  $r = Send-Request 'codex' $url $key $body
  $msg = Get-Message $r.Body
  switch ($r.Code) {
    200 { Info '  PASS  the gateway answered (HTTP 200)' }
    404 {
      if (Test-HasErrorBody $r.Body) { Err "Codex: HTTP 404: $msg (if this is about the model, set TF_CODEX_TEST_MODEL)" }
      else {
        Info "  Codex gateway not available yet (HTTP 404 at $url/responses). Codex is configured; try again later with: setup.ps1 test -CodexOnly"
        $script:CodexResult = 'gateway not available yet'; return
      }
    }
    401 { Err 'Codex: the gateway rejected the key (HTTP 401). Check the key, then run install again.' }
    403 { Err "Codex: the gateway refused the request (HTTP 403): $msg" }
    400 { Err "Codex: HTTP 400: $msg (if this is about the model, set TF_CODEX_TEST_MODEL)" }
    0   { Err ("Codex: could not reach $url. Check your network or VPN. " + $r.Body) }
    default { Err "Codex: unexpected HTTP $($r.Code): $msg" }
  }
  if ($r.Code -ne 200) { $script:Failed = $true; return }
  $script:CodexResult = 'PASS'

  Info 'Codex test 2/2: a prompt holding a fake AWS access key (made up just now, not a real credential)'
  $body = @{ model = $CodexTestModel; input = ('use access key ' + (New-FakeAwsKey) + ' for the deploy'); max_output_tokens = 16; store = $false } | ConvertTo-Json -Depth 5
  Test-Block 'Codex' (Send-Request 'codex' $url $key $body)
}

function Invoke-Tests([bool]$doClaude, [bool]$doCodex) {
  if ($doClaude) { Test-Claude }
  if ($doCodex) { Test-Codex }
  Info ''
  if ($doClaude) { Info "Claude Code gateway check: $($script:ClaudeResult)" }
  if ($doCodex) { Info "Codex gateway check:       $($script:CodexResult)" }
}

# ---- commands -----------------------------------------------------------------
if ($ClaudeOnly -and $CodexOnly) { Fail 'use only one of -ClaudeOnly and -CodexOnly' }

function Invoke-Install {
  $doClaude = [bool]$ClaudeOnly; $doCodex = [bool]$CodexOnly
  if (-not $ClaudeOnly -and -not $CodexOnly) {
    $doClaude = Test-ClaudeFound; $doCodex = Test-CodexFound
    if (-not $doClaude -and -not $doCodex) { Fail 'found neither Claude Code nor Codex on this PC. Install one first, or force one with -ClaudeOnly or -CodexOnly.' }
  }
  if ($doClaude) { Info 'Setting up: Claude Code' }
  if ($doCodex) { Info 'Setting up: Codex' }

  # Every check that can fail runs before the key prompt, so a bad config file changes nothing.
  if ($doClaude) { Invoke-ClaudePrecheck }
  if ($doCodex) { New-Item -ItemType Directory -Force -Path $CodexDir | Out-Null; $null = Get-CodexCandidate }

  if ($KeyStdin) { $plain = [Console]::In.ReadLine() }
  else {
    $sec = Read-Host -AsSecureString 'Gateway key from Traceforce (input hidden)'
    $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
  }
  if ($null -eq $plain) { $plain = '' }
  $plain = $plain -replace '\s', ''
  if (-not $plain) { Fail 'empty key' }
  if ($plain -notmatch '^[A-Za-z0-9._~+/=-]+$') { Fail 'the key has unexpected characters. Paste only the key.' }
  $secure = ConvertTo-SecureString $plain -AsPlainText -Force
  Save-Key $secure
  if ((Read-Key) -ne $plain) { Fail 'the saved key does not read back correctly' }
  Remove-Variable plain
  Info "Saved the key, encrypted for your Windows account, in $StoreDir"

  if ($doClaude) { Invoke-ClaudeConfigure }
  if ($doCodex) { Invoke-CodexConfigure }
  if (-not $CodexOnly) { Invoke-DesktopConfigure }

  if (-not $SkipTest) { Info ''; Invoke-Tests $doClaude $doCodex }
  Info ''
  $names = @(); if ($doClaude) { $names += 'Claude Code' }; if ($doCodex) { $names += 'Codex' }
  Info ('Done. Set up: ' + ($names -join ', '))
  if ($doClaude) { Info '  Claude Code: quit and reopen it. Its /status screen should show the gateway URL.' }
  if ($doCodex) { Info '  Codex: quit and reopen Codex (CLI and app). Codex reads config.toml only when it starts.' }
  if ($script:DesktopFile -and (Test-DesktopFound)) { Show-DesktopSteps }
  Info 'To undo: powershell -ExecutionPolicy Bypass -File .\setup.ps1 uninstall'
  if ($script:Failed) { Fail 'the settings are written, but a gateway check failed (see above).' }
}

function Invoke-Test {
  $doClaude = [bool]$ClaudeOnly; $doCodex = [bool]$CodexOnly
  if (-not $ClaudeOnly -and -not $CodexOnly) {
    $doClaude = [bool](Get-Setting $Settings 'env.ANTHROPIC_BASE_URL'); $doCodex = [bool](Get-CodexBlockUrl)
    if (-not $doClaude -and -not $doCodex) { Fail 'neither Claude Code nor Codex is set up. Run install first.' }
  }
  Invoke-Tests $doClaude $doCodex
  if ($script:Failed) { exit 1 }
}

function Invoke-Uninstall {
  Invoke-ClaudeUnconfigure
  Invoke-CodexUnconfigure
  Invoke-DesktopUnconfigure
  if (Remove-KeyStore) { Info "Deleted the saved key ($StoreDir)." } else { Info 'No saved key to delete.' }
  Info 'Claude Code goes back to its normal sign-in. Quit and reopen it.'
  Info 'Codex goes back to its previous provider. Quit and reopen Codex (CLI and app).'
}

function Show-Status {
  $url = Get-Setting $Settings 'env.ANTHROPIC_BASE_URL'
  $h = Get-Setting $Settings 'apiKeyHelper'
  Info ('Saved key:      ' + $(if (Read-Key) { 'present' } else { 'missing' }) + " ($StoreDir)")
  Info ''
  Info 'Claude Code'
  Info "  Settings file:  $Settings"
  Info ('  Gateway URL:    ' + $(if ($url) { $url } else { '<not set>' }))
  Info ('  Key helper:     ' + $(if ($h -eq $Helper) { 'set by this script' } elseif ($h) { $h } else { '<not set>' }))
  Info ('  Scout on PC:    ' + $(if (Test-Path -LiteralPath $Managed) { 'yes (managed settings found; left untouched)' } else { 'no' }))
  Test-Conflicts
  Info ''
  Info 'Claude Desktop'
  Info ('  App:            ' + $(if (Test-DesktopFound) { 'found' } else { 'not found' }))
  $dj = Get-DesktopJsonPath
  Info ('  Import file:    ' + $(if (Test-Path -LiteralPath $dj) { $dj } else { '<not written>' }))
  Info ''
  Info 'Codex'
  Info "  Config file:    $CodexCfg"
  $cu = Get-CodexBlockUrl
  Info ('  Gateway URL:    ' + $(if ($cu) { $cu } else { '<not set by this script>' }))
  $f = Read-TextFile $CodexCfg
  $mp = Get-TomlTopValue $f.Text 'model_provider'
  Info ('  model_provider: ' + $(if ($mp) { $mp } else { '<not set: Codex default>' }))
  foreach ($l in (Split-TomlLines $f.Text).Lines) {
    if ($l.StartsWith($Disabled, [StringComparison]::Ordinal)) { Info ('  Disabled line:  ' + $l.Substring($Disabled.Length).TrimEnd("`r") + ' (restored by uninstall)'); break }
  }
  $bin = Get-CodexBin
  Info ('  Codex command:  ' + $(if ($bin) { $bin } else { '<not found on PATH>' }))
  if ($bin -and $f.Exists) {
    if ((Test-CodexConfig $f.Text $f.Bom) -eq 0) { Info '  Config check:   Codex loads it without errors' }
    else { Info '  Config check:   Codex reports an error:'; Show-CodexErr }
  }
  Test-CodexConflicts
}

switch ($Command.ToLower()) {
  'install'   { Invoke-Install }
  'test'      { Invoke-Test }
  'status'    { Show-Status }
  'uninstall' { Invoke-Uninstall }
  default {
    foreach ($l in (Get-Content -LiteralPath $PSCommandPath)) { if ($l -eq '#>') { break }; if ($l -ne '<#') { Write-Host $l } }
  }
}
