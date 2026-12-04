<#
.SYNOPSIS
    Task Notifier for Claude Code: native Windows toast notifications.

.DESCRIPTION
    Claude Code runs this script from the hooks in hooks/hooks.json. Each hook passes
    the event as JSON on stdin.

      -HookEvent Prompt     (UserPromptSubmit) remembers when a prompt started and what it was
      -HookEvent Stop       (Stop)             "task complete" toast for that chat
      -HookEvent Attention  (Notification)     "Claude needs you" toast (permission or question)
      -HookEvent Error      (StopFailure)      "task stopped" toast (rate limit, overload, ...)

    Manual use:
      notify.ps1 -Test               show a sample toast
      notify.ps1 -History [-Days 7]  print the recently completed tasks

    Every chat (Claude session) gets its own toast, tagged with the session id, so
    parallel chats never overwrite each other and a newer toast from the same chat
    replaces the older one in the Action Center.

    The script must never break Claude: all errors are caught, written to
    notifier.log in the data folder, and the exit code is always 0.

    Compatible with Windows PowerShell 5.1 (the toast API is not available in pwsh 7).
    Kept ASCII-only on purpose so PowerShell 5.1 reads it correctly without a BOM.
#>
[CmdletBinding()]
param(
    [ValidateSet('', 'Prompt', 'Stop', 'Attention', 'Error')]
    [string]$HookEvent = '',
    [string]$DataDir = '',
    [string]$InputFile = '',
    [switch]$Test,
    [switch]$History,
    [int]$Days = 1,
    [switch]$DryRun
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:AppId          = 'ClaudeCode.TaskNotifier'
$script:AppName        = 'Claude Code'
$script:PowerShellAppId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
$script:ToastGroup     = 'claude-tasks'
$script:IsWindowsOS    = ($env:OS -eq 'Windows_NT')
$script:PluginRoot     = Split-Path -Parent $PSScriptRoot
$script:Data           = $null
$script:Utf8NoBom      = New-Object System.Text.UTF8Encoding($false)

# ---------------------------------------------------------------- helpers

function Get-Glyph {
    param([int[]]$CodePoints)
    ($CodePoints | ForEach-Object { [char]::ConvertFromUtf32($_) }) -join ''
}

$script:IconDone  = Get-Glyph 0x2705          # white heavy check mark
$script:IconWait  = Get-Glyph 0x23F3          # hourglass
$script:IconError = Get-Glyph 0x26A0, 0xFE0F  # warning sign
$script:Ellipsis  = [string][char]0x2026
$script:Dot       = [string][char]0x00B7      # middle dot

function Write-NotifierLog {
    param([string]$Message)
    if (-not $script:Data) { return }
    try {
        $path = Join-Path $script:Data 'notifier.log'
        if ((Test-Path -LiteralPath $path) -and ((Get-Item -LiteralPath $path).Length -gt 256KB)) {
            Remove-Item -LiteralPath $path -Force
        }
        $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $PID, $Message
        [System.IO.File]::AppendAllText($path, $line + [Environment]::NewLine, $script:Utf8NoBom)
    } catch { }
}

function Get-Field {
    param($Object, [string]$Name, $Default = '')
    if ($null -eq $Object) { return $Default }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $Default }
    return $prop.Value
}

function Get-Option {
    param([string]$Name, [string]$Default = '')
    foreach ($candidate in @("CLAUDE_PLUGIN_OPTION_$Name", ("CLAUDE_PLUGIN_OPTION_$Name").ToUpperInvariant())) {
        $value = [Environment]::GetEnvironmentVariable($candidate)
        if (-not [string]::IsNullOrWhiteSpace($value) -and -not $value.StartsWith('${')) {
            return $value.Trim()
        }
    }
    return $Default
}

function Get-BoolOption {
    param([string]$Name, [bool]$Default)
    $value = Get-Option $Name ''
    if ($value -eq '') { return $Default }
    return (@('true', '1', 'yes', 'on') -contains $value.ToLowerInvariant())
}

function Get-NumberOption {
    param([string]$Name, [double]$Default)
    $value = Get-Option $Name ''
    $parsed = 0.0
    if ($value -ne '' -and [double]::TryParse($value, [Globalization.NumberStyles]::Float,
            [Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
        return $parsed
    }
    return $Default
}

function Resolve-DataDir {
    $dir = $DataDir
    if ([string]::IsNullOrWhiteSpace($dir) -or $dir.Contains('${')) { $dir = $env:CLAUDE_PLUGIN_DATA }
    if ([string]::IsNullOrWhiteSpace($dir) -or $dir.Contains('${')) {
        # Run by hand or from Claude's shell (no CLAUDE_PLUGIN_DATA there): use the plugin's own data
        # folder, the most recently used one if the marketplace was renamed.
        $userHome = $env:USERPROFILE
        if (-not $userHome) { $userHome = $env:HOME }
        if ($userHome) {
            $found = Get-ChildItem -LiteralPath (Join-Path (Join-Path (Join-Path $userHome '.claude') 'plugins') 'data') `
                -Directory -Filter 'task-notifier-*' -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($found) { $dir = $found.FullName }
        }
    }
    if ([string]::IsNullOrWhiteSpace($dir) -or $dir.Contains('${')) {
        $base = $env:LOCALAPPDATA
        if (-not $base) { $base = [System.IO.Path]::GetTempPath() }
        $dir = Join-Path $base 'claude-task-notifier'
    }
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    return $dir
}

function Get-UnixNow {
    return ([DateTime]::UtcNow - [DateTime]::new(1970, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)).TotalSeconds
}

function Format-Snippet {
    param([string]$Text, [int]$Max = 120)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $t = $Text
    $t = $t -replace '(?s)```.*?```', ' [code] '
    $t = $t -replace '\[([^\]]+)\]\([^)]*\)', '$1'          # markdown links -> text
    $t = $t -replace '(?m)^\s{0,3}#{1,6}\s*', ''            # headings
    $t = $t -replace '(?m)^\s*(?:[-*+]|\d+\.)\s+', ''       # list markers
    $t = $t -replace '\*\*|__|`', ''                         # bold, code ticks
    $t = $t -replace '[\x00-\x08\x0B\x0C\x0E-\x1F]', ''      # characters XML cannot hold
    $t = ($t -replace '\s+', ' ').Trim()
    if ($t.Length -gt $Max) {
        $cut = $Max - 1
        if ($cut -gt 0 -and [char]::IsHighSurrogate($t[$cut - 1])) { $cut-- }
        $t = $t.Substring(0, $cut).TrimEnd() + $script:Ellipsis
    }
    return $t
}

function Format-Duration {
    param([double]$Seconds)
    if ($Seconds -lt 0) { return '' }
    $ts = [TimeSpan]::FromSeconds([Math]::Round($Seconds))
    if ($ts.TotalHours -ge 1) { return ('{0}h {1}m' -f [int][Math]::Floor($ts.TotalHours), $ts.Minutes) }
    if ($ts.TotalMinutes -ge 1) { return ('{0}m {1}s' -f $ts.Minutes, $ts.Seconds) }
    return ('{0}s' -f $ts.Seconds)
}

function Get-ProjectName {
    param([string]$Cwd)
    if ([string]::IsNullOrWhiteSpace($Cwd)) { return 'Claude Code' }
    $parts = @($Cwd.TrimEnd('\', '/') -split '[\\/]')
    $leaf = $parts[$parts.Count - 1]
    if ([string]::IsNullOrWhiteSpace($leaf)) { return $Cwd }
    return $leaf
}

function Get-GitBranch {
    param([string]$Cwd)
    try {
        $dir = $Cwd
        for ($i = 0; $i -lt 8 -and $dir; $i++) {
            $gitDir = Join-Path $dir '.git'
            if (Test-Path -LiteralPath $gitDir) {
                # Submodules and worktrees have a ".git" file that points at the real git folder.
                if (Test-Path -LiteralPath $gitDir -PathType Leaf) {
                    if (([System.IO.File]::ReadAllText($gitDir)) -notmatch '^gitdir:\s*(.+?)\s*$') { return '' }
                    $gitDir = [System.IO.Path]::Combine($dir, $Matches[1])
                }
                $head = Join-Path $gitDir 'HEAD'
                if (-not (Test-Path -LiteralPath $head -PathType Leaf)) { return '' }
                $content = ([System.IO.File]::ReadAllText($head)).Trim()
                if ($content -match '^ref:\s*refs/heads/(.+)$') { return $Matches[1] }
                if ($content.Length -ge 7) { return $content.Substring(0, 7) }
                return ''
            }
            $parent = Split-Path -Parent $dir
            if ($parent -eq $dir) { break }
            $dir = $parent
        }
    } catch { }
    return ''
}

# ---------------------------------------------------------------- per-chat state

function Get-SessionPath {
    param([string]$SessionId)
    $safe = $SessionId -replace '[^A-Za-z0-9_-]', ''
    if (-not $safe) { $safe = 'unknown' }
    $dir = Join-Path $script:Data 'sessions'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    return (Join-Path $dir ($safe + '.json'))
}

function Read-SessionState {
    param([string]$SessionId)
    $path = Get-SessionPath $SessionId
    if (Test-Path -LiteralPath $path) {
        try {
            $obj = [System.IO.File]::ReadAllText($path, $script:Utf8NoBom) | ConvertFrom-Json
            return @{
                label       = [string](Get-Field $obj 'label' '')
                last_prompt = [string](Get-Field $obj 'last_prompt' '')
                started     = [double](Get-Field $obj 'started' 0)
                prompts     = [int](Get-Field $obj 'prompts' 0)
                # Space-separated agent ids (a plain string: PowerShell 5.1 mangles one-item JSON arrays).
                known_agents = [string](Get-Field $obj 'known_agents' '')
                old_agents   = [string](Get-Field $obj 'old_agents' '')
            }
        } catch {
            Write-NotifierLog "Could not read state ${path}: $($_.Exception.Message)"
        }
    }
    return @{ label = ''; last_prompt = ''; started = 0.0; prompts = 0; known_agents = ''; old_agents = '' }
}

function Write-SessionState {
    param([string]$SessionId, [hashtable]$State)
    $path = Get-SessionPath $SessionId
    $json = New-Object PSObject -Property $State | ConvertTo-Json -Compress
    [System.IO.File]::WriteAllText($path, $json, $script:Utf8NoBom)
}

function Remove-OldSessions {
    try {
        $dir = Join-Path $script:Data 'sessions'
        if (-not (Test-Path -LiteralPath $dir)) { return }
        $limit = (Get-Date).AddDays(-14)
        Get-ChildItem -LiteralPath $dir -Filter '*.json' |
            Where-Object { $_.LastWriteTime -lt $limit } |
            Remove-Item -Force -ErrorAction SilentlyContinue
    } catch { }
}

function ConvertFrom-IsoTime {
    param([string]$Text)
    $parsed = [DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse($Text, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) {
        return ($parsed.UtcDateTime - [DateTime]::new(1970, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)).TotalSeconds
    }
    return 0.0
}

function Get-PromptText {
    # Text of a real user prompt entry, or '' for tool results, meta and command entries.
    param($Entry)
    if ((Get-Field $Entry 'isMeta' $false) -eq $true) { return '' }
    $content = Get-Field (Get-Field $Entry 'message' $null) 'content' $null
    $text = ''
    if ($content -is [string]) {
        $text = $content
    } elseif ($null -ne $content) {
        foreach ($part in @($content)) {
            if ((Get-Field $part 'type' '') -eq 'text') { $text = [string](Get-Field $part 'text' ''); break }
        }
    }
    if ($text.TrimStart().StartsWith('<')) { return '' }   # <command-name>, <local-command-stdout>, ...
    return $text
}

function Get-TranscriptInfo {
    # One pass over the chat transcript (JSONL) to recover:
    #   title        the chat title VS Code shows ("custom-title" if renamed, else "ai-title")
    #   first_prompt the first thing you asked in this chat
    #   prompt_start when the prompt that just finished was sent (unix seconds)
    # This is the fallback when the async UserPromptSubmit hook has not written state yet.
    param([string]$TranscriptPath, [string]$PromptId)
    $info = @{ title = ''; first_prompt = ''; prompt_start = 0.0; agent_report = $false }
    if ([string]::IsNullOrWhiteSpace($TranscriptPath)) { return $info }
    try {
        if (-not (Test-Path -LiteralPath $TranscriptPath -PathType Leaf)) { return $info }
        if ((Get-Item -LiteralPath $TranscriptPath).Length -gt 100MB) { return $info }
        $custom = ''
        $ai = ''
        $lastPromptStart = 0.0
        $idMarker = ''
        if ($PromptId) { $idMarker = '"promptId":"' + $PromptId + '"' }
        $stream = New-Object System.IO.FileStream($TranscriptPath, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read, ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
        try {
            $reader = New-Object System.IO.StreamReader($stream, $script:Utf8NoBom)
            while ($null -ne ($line = $reader.ReadLine())) {
                if ($line.Contains('"custom-title"') -or $line.Contains('"ai-title"')) {
                    try {
                        $entry = $line | ConvertFrom-Json
                        $type = Get-Field $entry 'type' ''
                        if ($type -eq 'custom-title') { $custom = [string](Get-Field $entry 'customTitle' $custom) }
                        elseif ($type -eq 'ai-title') { $ai = [string](Get-Field $entry 'aiTitle' $ai) }
                    } catch { }
                    continue
                }
                if (-not $line.Contains('"type":"user"') -or $line.Contains('"tool_use_id"')) { continue }
                $isThisPrompt = ($idMarker -and $line.Contains($idMarker))
                if ($isThisPrompt -and $line.Contains('<task-notification>')) { $info.agent_report = $true }
                if ($info.first_prompt -and -not $isThisPrompt -and $line.Length -gt 200000) { continue }
                try { $entry = $line | ConvertFrom-Json } catch { continue }
                if ((Get-Field $entry 'type' '') -ne 'user') { continue }
                # Read the raw ISO string (pwsh 7 would turn a parsed value into a local DateTime).
                $stampMatches = [regex]::Matches($line, '"timestamp":"([^"]+)"')
                $stamp = 0.0
                if ($stampMatches.Count -gt 0) {
                    $stamp = ConvertFrom-IsoTime $stampMatches[$stampMatches.Count - 1].Groups[1].Value
                }
                # Before the text check: a slash-command turn has only <command-...> and meta entries.
                if ($isThisPrompt -and $info.prompt_start -eq 0) { $info.prompt_start = $stamp }
                $text = Get-PromptText $entry
                if (-not $text) { continue }
                if (-not $info.first_prompt) { $info.first_prompt = $text }
                $lastPromptStart = $stamp
            }
        } finally {
            $stream.Dispose()
        }
        if ($info.prompt_start -eq 0) { $info.prompt_start = $lastPromptStart }
        if ($custom) { $info.title = $custom } else { $info.title = $ai }
    } catch {
        Write-NotifierLog "Could not read transcript: $($_.Exception.Message)"
    }
    return $info
}

function Get-ChatLabel {
    param([hashtable]$Transcript, [hashtable]$State)
    if ($Transcript.title) { return (Format-Snippet $Transcript.title 70) }
    if ($State.label) { return $State.label }
    if ($Transcript.first_prompt) { return (Format-Snippet $Transcript.first_prompt 70) }
    return ''
}

function Get-HookTranscript {
    param($Hook)
    return Get-TranscriptInfo ([string](Get-Field $Hook 'transcript_path' '')) ([string](Get-Field $Hook 'prompt_id' ''))
}

# ---------------------------------------------------------------- editor helpers

function Get-EditorScheme {
    $choice = (Get-Option 'click_opens' 'auto').ToLowerInvariant()
    if ($choice -ne 'auto') { return $choice }
    $map = @{
        'code'            = 'vscode'
        'code - insiders' = 'vscode-insiders'
        'cursor'          = 'cursor'
        'windsurf'        = 'windsurf'
        'vscodium'        = 'vscodium'
        'codium'          = 'vscodium'
    }
    try {
        if ($env:VSCODE_PID) {
            $proc = Get-Process -Id ([int]$env:VSCODE_PID) -ErrorAction SilentlyContinue
            if ($proc) {
                $name = $proc.ProcessName.ToLowerInvariant()
                if ($map.ContainsKey($name)) { return $map[$name] }
            }
        }
        $hint = ('{0} {1}' -f $env:VSCODE_GIT_ASKPASS_NODE, $env:VSCODE_CWD).ToLowerInvariant()
        if ($hint.Contains('insiders')) { return 'vscode-insiders' }
        if ($hint.Contains('cursor')) { return 'cursor' }
        if ($hint.Contains('windsurf')) { return 'windsurf' }
    } catch { }
    return 'vscode'
}

function Get-LaunchUri {
    param([string]$Cwd)
    if ([string]::IsNullOrWhiteSpace($Cwd)) { return '' }
    $scheme = Get-EditorScheme
    if ($scheme -eq 'none') { return '' }
    $path = $Cwd -replace '\\', '/'
    $segments = foreach ($segment in $path.Split('/')) {
        if ($segment -match '^[A-Za-z]:$') { $segment } else { [Uri]::EscapeDataString($segment) }
    }
    $encoded = ($segments -join '/')
    if (-not $encoded.StartsWith('/')) { $encoded = '/' + $encoded }
    return ('{0}://file{1}' -f $scheme, $encoded)
}

function Test-ProjectWindowFocused {
    # True when the active window is an editor window whose title contains the
    # project folder name (VS Code titles look like "file - folder - Visual Studio Code").
    param([string]$Cwd)
    if (-not $script:IsWindowsOS) { return $false }
    try {
        if (-not ('TaskNotifier.Win32' -as [type])) {
            Add-Type -Namespace TaskNotifier -Name Win32 -MemberDefinition @'
[DllImport("user32.dll")]
public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll", CharSet = CharSet.Unicode)]
public static extern int GetWindowText(IntPtr hWnd, System.Text.StringBuilder text, int count);
[DllImport("user32.dll")]
public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
'@
        }
        $handle = [TaskNotifier.Win32]::GetForegroundWindow()
        if ($handle -eq [IntPtr]::Zero) { return $false }
        $procId = [uint32]0
        [void][TaskNotifier.Win32]::GetWindowThreadProcessId($handle, [ref]$procId)
        $proc = Get-Process -Id ([int]$procId) -ErrorAction SilentlyContinue
        $editors = @('code', 'code - insiders', 'cursor', 'windsurf', 'vscodium', 'codium')
        if (-not $proc -or ($editors -notcontains $proc.ProcessName.ToLowerInvariant())) { return $false }
        $buffer = New-Object System.Text.StringBuilder 512
        [void][TaskNotifier.Win32]::GetWindowText($handle, $buffer, 512)
        $title = $buffer.ToString()
        $leaf = Get-ProjectName $Cwd
        return ($title.IndexOf($leaf, [StringComparison]::OrdinalIgnoreCase) -ge 0)
    } catch {
        Write-NotifierLog "Focus check failed: $($_.Exception.Message)"
        return $false
    }
}

# ---------------------------------------------------------------- toast

function ConvertTo-XmlText {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    return [System.Security.SecurityElement]::Escape($Text)
}

function Get-IconPath {
    $icon = Join-Path (Join-Path $script:PluginRoot 'assets') 'icon.png'
    if (Test-Path -LiteralPath $icon) { return (Resolve-Path -LiteralPath $icon).ProviderPath }
    return ''
}

function New-ToastXml {
    param(
        [string]$Title,
        [string[]]$Lines,
        [string]$Attribution,
        [string]$LaunchUri,
        [string]$Sound,
        [bool]$Persistent,
        [string]$IconPath
    )
    $sb = New-Object System.Text.StringBuilder
    $toastAttrs = ''
    if ($LaunchUri) { $toastAttrs += ' activationType="protocol" launch="{0}"' -f (ConvertTo-XmlText $LaunchUri) }
    if ($Persistent) { $toastAttrs += ' duration="long"' }
    [void]$sb.Append("<toast$toastAttrs>")
    [void]$sb.Append('<visual><binding template="ToastGeneric">')
    [void]$sb.Append('<text hint-maxLines="1">' + (ConvertTo-XmlText $Title) + '</text>')
    $count = 0
    foreach ($line in $Lines) {
        if ($line -and $count -lt 2) {
            [void]$sb.Append('<text>' + (ConvertTo-XmlText $line) + '</text>')
            $count++
        }
    }
    if ($Attribution) {
        [void]$sb.Append('<text placement="attribution">' + (ConvertTo-XmlText $Attribution) + '</text>')
    }
    if ($IconPath) {
        $iconUri = ([Uri]$IconPath).AbsoluteUri
        [void]$sb.Append('<image placement="appLogoOverride" src="' + (ConvertTo-XmlText $iconUri) + '"/>')
    }
    [void]$sb.Append('</binding></visual>')
    if ($LaunchUri) {
        [void]$sb.Append('<actions><action content="Open project" activationType="protocol" arguments="' +
            (ConvertTo-XmlText $LaunchUri) + '"/><action content="Dismiss" activationType="system" arguments="dismiss"/></actions>')
    }
    if ($Sound -eq 'Silent') {
        [void]$sb.Append('<audio silent="true"/>')
    } else {
        $valid = @('Default', 'IM', 'Mail', 'Reminder', 'SMS')
        if ($valid -notcontains $Sound) { $Sound = 'Default' }
        [void]$sb.Append('<audio src="ms-winsoundevent:Notification.' + $Sound + '"/>')
    }
    [void]$sb.Append('</toast>')
    return $sb.ToString()
}

function Get-ToastAppId {
    param([string]$IconPath)
    if ((Get-Option 'sender' 'Claude Code') -eq 'Windows PowerShell') { return $script:PowerShellAppId }
    try {
        # Registering an AppUserModelID lets an unpackaged script show toasts under
        # its own name and icon (Settings > System > Notifications lists it too).
        $key = "HKCU:\Software\Classes\AppUserModelId\$($script:AppId)"
        if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
        $current = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
        if ((Get-Field $current 'DisplayName' '') -ne $script:AppName) {
            Set-ItemProperty -Path $key -Name 'DisplayName' -Value $script:AppName
        }
        if ($IconPath -and (Get-Field $current 'IconUri' '') -ne $IconPath) {
            Set-ItemProperty -Path $key -Name 'IconUri' -Value $IconPath
        }
        if ((Get-Field $current 'ShowInSettings' $null) -ne 1) {
            New-ItemProperty -Path $key -Name 'ShowInSettings' -Value 1 -PropertyType DWord -Force | Out-Null
        }
        return $script:AppId
    } catch {
        Write-NotifierLog "AUMID registration failed, using PowerShell sender: $($_.Exception.Message)"
        return $script:PowerShellAppId
    }
}

function Show-WindowsToast {
    param([string]$Xml, [string]$Tag, [string]$AppId)
    $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
    $null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
    $doc = New-Object Windows.Data.Xml.Dom.XmlDocument
    $doc.LoadXml($Xml)
    $toast = New-Object Windows.UI.Notifications.ToastNotification $doc
    $toast.Tag = $Tag
    $toast.Group = $script:ToastGroup
    $toast.ExpirationTime = [DateTimeOffset]::Now.AddDays(2)
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($AppId).Show($toast)
}

function Remove-WindowsToast {
    param([string]$Tag, [string]$AppId)
    if (-not $script:IsWindowsOS -or $DryRun) { return }
    try {
        $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        [Windows.UI.Notifications.ToastNotificationManager]::History.Remove($Tag, $script:ToastGroup, $AppId)
    } catch { }
}

function Get-ToastTag {
    param([string]$Kind, [string]$SessionId)
    $safe = $SessionId -replace '[^A-Za-z0-9-]', ''
    if (-not $safe) { $safe = 'unknown' }
    $tag = "$Kind-$safe"
    if ($tag.Length -gt 64) { $tag = $tag.Substring(0, 64) }   # Windows limit
    return $tag
}

# ---------------------------------------------------------------- phone push (ntfy)

function Send-PhonePush {
    param([string]$Title, [string]$Message, [string]$Tag, [int]$Priority)
    $target = Get-Option 'phone_push' ''
    if (-not $target) { return $false }
    if ($target -match '^(https?://.+)/([^/]+)/?$') {
        $server = $Matches[1]
        $topic = $Matches[2]
    } else {
        $server = 'https://ntfy.sh'
        $topic = $target
    }
    $payload = @{ topic = $topic; title = $Title; message = $Message; tags = @($Tag); priority = $Priority }
    $json = $payload | ConvertTo-Json -Compress
    if ($DryRun) {
        Write-NotifierLog "DryRun push to $server topic $topic"
        return $true
    }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    } catch { }
    try {
        Invoke-RestMethod -Method Post -Uri $server -Body ([System.Text.Encoding]::UTF8.GetBytes($json)) `
            -ContentType 'application/json; charset=utf-8' -TimeoutSec 8 | Out-Null
        return $true
    } catch {
        Write-NotifierLog "Phone push failed: $($_.Exception.Message)"
        return $false
    }
}

# ---------------------------------------------------------------- history

function Add-HistoryEntry {
    param([hashtable]$Entry)
    if (-not (Get-BoolOption 'keep_history' $true)) { return }
    try {
        $path = Join-Path $script:Data 'history.jsonl'
        $line = (New-Object PSObject -Property $Entry) | ConvertTo-Json -Compress
        [System.IO.File]::AppendAllText($path, $line + "`n", $script:Utf8NoBom)
        if ((Get-Item -LiteralPath $path).Length -gt 1MB) {
            $keep = [System.IO.File]::ReadAllLines($path, $script:Utf8NoBom) | Select-Object -Last 2000
            [System.IO.File]::WriteAllLines($path, [string[]]$keep, $script:Utf8NoBom)
        }
    } catch {
        Write-NotifierLog "History write failed: $($_.Exception.Message)"
    }
}

function Show-TaskHistory {
    param([int]$LastDays)
    if ($LastDays -lt 1) { $LastDays = 1 }
    $path = Join-Path $script:Data 'history.jsonl'
    if (-not (Test-Path -LiteralPath $path)) {
        Write-Output 'No task history yet. Finish a prompt with the plugin enabled and try again.'
        return
    }
    $since = (Get-Date).Date.AddDays(1 - $LastDays)
    $rows = New-Object System.Collections.ArrayList
    foreach ($line in [System.IO.File]::ReadAllLines($path, $script:Utf8NoBom)) {
        if (-not $line.Trim()) { continue }
        try { $entry = $line | ConvertFrom-Json } catch { continue }
        $when = [DateTime]::MinValue
        $stamp = [string](Get-Field $entry 'time' '')
        if (-not [DateTime]::TryParse($stamp, [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind, [ref]$when)) { continue }
        $when = $when.ToLocalTime()
        if ($when -lt $since) { continue }
        [void]$rows.Add([PSCustomObject]@{
            Time     = $when.ToString('yyyy-MM-dd HH:mm')
            Result   = [string](Get-Field $entry 'event' '')
            Project  = [string](Get-Field $entry 'project' '')
            Duration = Format-Duration ([double](Get-Field $entry 'duration_s' -1))
            Seconds  = [double](Get-Field $entry 'duration_s' -1)
            Chat     = [string](Get-Field $entry 'chat' '')
        })
    }
    if ($rows.Count -eq 0) {
        Write-Output ("No tasks recorded in the last {0} day(s)." -f $LastDays)
        return
    }
    $done = @($rows | Where-Object { $_.Result -eq 'complete' })
    $errors = @($rows | Where-Object { $_.Result -eq 'error' })
    $total = 0.0
    foreach ($r in $done) { if ($r.Seconds -gt 0) { $total += $r.Seconds } }
    Write-Output ("Task history, last {0} day(s): {1} completed, {2} errors, {3} of Claude working time." -f `
        $LastDays, $done.Count, $errors.Count, (Format-Duration $total))
    Write-Output ''
    $rows | Select-Object Time, Result, Project, Duration, Chat | Format-Table -AutoSize -Wrap | Out-String -Width 200 | Write-Output
    Write-Output ''
    Write-Output 'Per project:'
    $rows | Where-Object { $_.Result -eq 'complete' } | Group-Object Project | ForEach-Object {
        $sum = 0.0
        foreach ($r in $_.Group) { if ($r.Seconds -gt 0) { $sum += $r.Seconds } }
        Write-Output ("  {0}: {1} task(s), {2}" -f $_.Name, $_.Count, (Format-Duration $sum))
    }
}

# ---------------------------------------------------------------- publishing

function Publish-Notification {
    param(
        [string]$Kind,           # done | attn | error
        [string]$SessionId,
        [string]$Cwd,
        [string]$Title,
        [string[]]$Lines,
        [string]$Attribution,
        [bool]$Persistent,
        [string]$PushTag,
        [int]$PushPriority,
        [bool]$Force
    )
    $result = [ordered]@{
        kind = $Kind; shown = $false; skipped = ''; tag = ''; launch = ''; xml = ''; pushed = $false
    }

    if (-not $Force -and (Get-BoolOption 'skip_when_focused' $false) -and (Test-ProjectWindowFocused $Cwd)) {
        $result.skipped = 'editor window is focused'
        return $result
    }

    $icon = Get-IconPath
    $launch = Get-LaunchUri $Cwd
    $sound = Get-Option 'sound' 'Default'
    $xml = New-ToastXml -Title $Title -Lines $Lines -Attribution $Attribution -LaunchUri $launch `
        -Sound $sound -Persistent $Persistent -IconPath $icon
    $tag = Get-ToastTag $Kind $SessionId
    $result.tag = $tag
    $result.launch = $launch
    $result.xml = $xml

    if ($DryRun) {
        $result.shown = $true
    } elseif ($script:IsWindowsOS) {
        $appId = Get-ToastAppId $icon
        if ($Kind -ne 'attn') { Remove-WindowsToast (Get-ToastTag 'attn' $SessionId) $appId }
        Show-WindowsToast -Xml $xml -Tag $tag -AppId $appId
        $result.shown = $true
    } else {
        $result.skipped = 'not running on Windows'
        Write-NotifierLog "Toast skipped (not Windows): $Title"
    }

    $pushBody = (@($Lines | Where-Object { $_ }) + @($Attribution | Where-Object { $_ })) -join "`n"
    $result.pushed = Send-PhonePush -Title $Title -Message $pushBody -Tag $PushTag -Priority $PushPriority
    return $result
}

function Write-DryRunResult {
    param($Result)
    if ($DryRun -and $null -ne $Result) {
        Write-Output ((New-Object PSObject -Property $Result) | ConvertTo-Json -Compress)
    }
}

# ---------------------------------------------------------------- event handlers

function Invoke-PromptEvent {
    param($Hook)
    $sessionId = [string](Get-Field $Hook 'session_id' '')
    $prompt = [string](Get-Field $Hook 'prompt' '')
    # A background agent reporting back also fires this hook; it is not a new prompt from you.
    if ($prompt.TrimStart().StartsWith('<task-notification>')) { return }
    $state = Read-SessionState $sessionId
    $snippet = Format-Snippet $prompt 100
    if (-not $state.label -and $snippet) { $state.label = Format-Snippet $prompt 70 }
    if ($snippet) { $state.last_prompt = $snippet }
    $state.started = Get-UnixNow
    $state.prompts = $state.prompts + 1
    $state.old_agents = $state.known_agents   # agents already running belong to earlier prompts
    Write-SessionState $sessionId $state
    if ((Get-Random -Maximum 20) -eq 0) { Remove-OldSessions }
    if ($DryRun) { Write-Output ((New-Object PSObject -Property $state) | ConvertTo-Json -Compress) }
}

function Invoke-StopEvent {
    param($Hook, [bool]$Force = $false)
    $sessionId = [string](Get-Field $Hook 'session_id' '')
    $cwd = [string](Get-Field $Hook 'cwd' '')
    $state = Read-SessionState $sessionId
    $agentTypes = @('subagent', 'workflow', 'teammate')   # not shells or monitors: a dev server would block every toast
    $running = @(@(Get-Field $Hook 'background_tasks' @()) | Where-Object { $agentTypes -contains (Get-Field $_ 'type' '') } |
        ForEach-Object { [string](Get-Field $_ 'id' '') })
    $state.known_agents = $running -join ' '
    # Wait only for agents this prompt started, not ones still running from an earlier prompt.
    # shortcut: if the async Prompt hook runs after a very fast Stop, those agents count as old (a toast per report, as with the option off).
    $old = @($state.old_agents -split ' ')
    $mine = @($running | Where-Object { $old -notcontains $_ }).Count
    if (-not $Force -and $mine -gt 0 -and (Get-BoolOption 'wait_for_agents' $false)) {
        # Keep the start time and write no history: the last agent's report turn finishes this task.
        Write-SessionState $sessionId $state
        return @{ kind = 'done'; shown = $false; skipped = ('waiting for {0} background agent(s)' -f $mine) }
    }
    $project = Get-ProjectName $cwd
    $branch = Get-GitBranch $cwd
    $transcript = Get-HookTranscript $Hook
    # The transcript wins: the async Prompt hook can lose the race and leave a stale start time.
    # An agent's report turn counts from your prompt instead, when wait_for_agents kept that start.
    $start = $transcript.prompt_start
    if ($start -le 0 -or ($transcript.agent_report -and $state.started -gt 0)) { $start = $state.started }
    $duration = -1.0
    if ($start -gt 0) { $duration = [Math]::Max(0, (Get-UnixNow) - $start) }
    $chat = Get-ChatLabel $transcript $state
    if (-not $state.last_prompt -and $transcript.first_prompt) { $state.last_prompt = Format-Snippet $transcript.first_prompt 100 }
    $reply = [string](Get-Field $Hook 'last_assistant_message' '')
    $background = @(Get-Field $Hook 'background_tasks' @()).Count

    if (-not $Force) {   # -Test is not a real task
        Add-HistoryEntry @{
            time = [DateTime]::UtcNow.ToString('o'); event = 'complete'; session = $sessionId
            project = $project; cwd = $cwd; branch = $branch; chat = $chat
            prompt = $state.last_prompt; duration_s = [Math]::Round($duration, 1)
        }
    }
    $state.started = 0
    Write-SessionState $sessionId $state

    if (-not $Force) {
        if (-not (Get-BoolOption 'notify_on_complete' $true)) { return @{ kind = 'done'; shown = $false; skipped = 'disabled' } }
        $minimum = Get-NumberOption 'min_seconds' 0
        if ($minimum -gt 0 -and $duration -ge 0 -and $duration -lt $minimum) {
            return @{ kind = 'done'; shown = $false; skipped = ('shorter than {0}s' -f $minimum) }
        }
    }

    $where = $project
    if ($branch) { $where = "$project ($branch)" }
    $title = '{0} Task complete {1} {2}' -f $script:IconDone, $script:Dot, $where
    $lines = @()
    if ($chat) { $lines += $chat }
    if ((Get-BoolOption 'show_reply_preview' $true) -and $reply) {
        $lines += (Format-Snippet $reply 140)
    } elseif ($state.last_prompt -and $state.last_prompt -ne $chat) {
        $lines += $state.last_prompt
    }
    if ($lines.Count -eq 0) { $lines += 'Claude finished and is waiting for your next message.' }
    $attribution = @()
    $took = Format-Duration $duration
    if ($took) { $attribution += "Took $took" }
    if ($background -gt 0) { $attribution += ('{0} background task(s) still running' -f $background) }

    return Publish-Notification -Kind 'done' -SessionId $sessionId -Cwd $cwd -Title $title -Lines $lines `
        -Attribution ($attribution -join " $($script:Dot) ") -Persistent $false `
        -PushTag 'white_check_mark' -PushPriority 3 -Force $Force
}

function Invoke-AttentionEvent {
    param($Hook)
    if (-not (Get-BoolOption 'notify_on_attention' $true)) { return @{ kind = 'attn'; shown = $false; skipped = 'disabled' } }
    $type = [string](Get-Field $Hook 'notification_type' '')
    # idle_prompt repeats the "task complete" toast a minute later; auth_success is not actionable.
    if (@('idle_prompt', 'auth_success') -contains $type) {
        return @{ kind = 'attn'; shown = $false; skipped = "ignored type $type" }
    }
    $sessionId = [string](Get-Field $Hook 'session_id' '')
    $cwd = [string](Get-Field $Hook 'cwd' '')
    $state = Read-SessionState $sessionId
    $message = Format-Snippet ([string](Get-Field $Hook 'message' '')) 140
    if (-not $message) { $message = 'Claude is waiting for you.' }
    $chat = Get-ChatLabel (Get-HookTranscript $Hook) $state
    $heading = 'Claude needs you'
    if ($type -like 'permission_prompt*') { $heading = 'Approval needed' }
    elseif ($type -eq 'elicitation_dialog') { $heading = 'Claude has a question' }
    $title = '{0} {1} {2} {3}' -f $script:IconWait, $heading, $script:Dot, (Get-ProjectName $cwd)
    return Publish-Notification -Kind 'attn' -SessionId $sessionId -Cwd $cwd -Title $title `
        -Lines @($message, $chat) -Attribution 'Waiting for your response' -Persistent $true `
        -PushTag 'hourglass_flowing_sand' -PushPriority 4 -Force $false
}

function Get-FriendlyError {
    param([string]$Code)
    switch ($Code) {
        'rate_limit'              { return 'Usage or rate limit reached' }
        'overloaded'              { return 'Claude is overloaded right now, try again shortly' }
        'authentication_failed'   { return 'Sign-in expired or failed' }
        'billing_error'           { return 'Billing problem on the account' }
        'max_output_tokens'       { return 'The reply hit the maximum output length' }
        'server_error'            { return 'Server error' }
        'invalid_request'         { return 'The request was rejected as invalid' }
        'model_not_found'         { return 'Model not available' }
        default {
            if ($Code) { return ($Code -replace '_', ' ') }
            return 'Unknown error'
        }
    }
}

function Invoke-ErrorEvent {
    param($Hook)
    $sessionId = [string](Get-Field $Hook 'session_id' '')
    $cwd = [string](Get-Field $Hook 'cwd' '')
    $state = Read-SessionState $sessionId
    $code = [string](Get-Field $Hook 'error' '')
    $details = Format-Snippet ([string](Get-Field $Hook 'error_details' '')) 120
    if (-not $details) { $details = Format-Snippet ([string](Get-Field $Hook 'last_assistant_message' '')) 120 }
    $chat = Get-ChatLabel (Get-HookTranscript $Hook) $state
    $project = Get-ProjectName $cwd
    Add-HistoryEntry @{
        time = [DateTime]::UtcNow.ToString('o'); event = 'error'; session = $sessionId
        project = $project; cwd = $cwd; chat = $chat; error = $code; duration_s = -1
    }
    if (-not (Get-BoolOption 'notify_on_error' $true)) { return @{ kind = 'error'; shown = $false; skipped = 'disabled' } }
    $title = '{0} Task stopped {1} {2}' -f $script:IconError, $script:Dot, $project
    $first = Get-FriendlyError $code
    if ($details) { $first = "$first`: $details" }
    return Publish-Notification -Kind 'error' -SessionId $sessionId -Cwd $cwd -Title $title `
        -Lines @($first, $chat) -Attribution 'Open the chat to retry' -Persistent $true `
        -PushTag 'warning' -PushPriority 4 -Force $false
}

function Read-HookInput {
    $raw = ''
    if ($InputFile) {
        $raw = [System.IO.File]::ReadAllText($InputFile, $script:Utf8NoBom)
    } elseif ([Console]::IsInputRedirected) {
        $reader = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), $script:Utf8NoBom)
        $raw = $reader.ReadToEnd()
    }
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return ($raw | ConvertFrom-Json)
}

function Invoke-Main {
    $script:Data = Resolve-DataDir

    if ($History) {
        Show-TaskHistory -LastDays $Days
        return
    }

    if ($Test) {
        $sample = [PSCustomObject]@{
            session_id             = 'task-notifier-test'
            cwd                    = (Get-Location).ProviderPath
            hook_event_name        = 'Stop'
            last_assistant_message = 'This is a sample notification from Task Notifier. If you can read this, notifications work.'
        }
        $state = Read-SessionState 'task-notifier-test'
        $state.label = 'Task Notifier self-test'
        $state.started = (Get-UnixNow) - 83
        Write-SessionState 'task-notifier-test' $state
        $result = Invoke-StopEvent -Hook $sample -Force $true
        Write-DryRunResult $result
        if (-not $DryRun) {
            if ($result.shown) {
                Write-Output 'Sample toast sent. Look at the bottom-right corner of your screen.'
                Write-Output 'Nothing there? Check Do Not Disturb / Focus, and Settings > System > Notifications > Claude Code.'
            } else {
                Write-Output "Sample toast was not shown: $($result.skipped)"
            }
            Write-Output "Data folder: $($script:Data)"
        }
        return
    }

    $hook = Read-HookInput
    $name = $HookEvent
    if (-not $name) {
        switch ([string](Get-Field $hook 'hook_event_name' '')) {
            'UserPromptSubmit' { $name = 'Prompt' }
            'Stop'             { $name = 'Stop' }
            'Notification'     { $name = 'Attention' }
            'StopFailure'      { $name = 'Error' }
        }
    }
    if ($null -eq $hook -or -not $name) {
        Write-NotifierLog "Nothing to do (event '$name', input present: $($null -ne $hook))"
        return
    }

    $result = $null
    switch ($name) {
        'Prompt'    { Invoke-PromptEvent $hook }
        'Stop'      { $result = Invoke-StopEvent $hook }
        'Attention' { $result = Invoke-AttentionEvent $hook }
        'Error'     { $result = Invoke-ErrorEvent $hook }
    }
    Write-DryRunResult $result
}

try {
    Invoke-Main
} catch {
    $where = ''
    if ($_.InvocationInfo) { $where = " (line $($_.InvocationInfo.ScriptLineNumber))" }
    Write-NotifierLog ("ERROR {0}{1}: {2}" -f $HookEvent, $where, $_.Exception.Message)
    if ($Test -or $History) { Write-Output "Task Notifier error: $($_.Exception.Message)" }
}
exit 0
