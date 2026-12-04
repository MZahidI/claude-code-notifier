<#
.SYNOPSIS
    Tests for scripts/notify.ps1. No extra modules needed.

.DESCRIPTION
    Runs notify.ps1 as a child process exactly like Claude Code does (hook JSON on
    stdin), but with -DryRun so no real toast is shown. -DryRun prints the toast
    XML and metadata as JSON, which the tests inspect.

    Windows:   powershell -ExecutionPolicy Bypass -File tests\run-tests.ps1
    Other OS:  pwsh -File tests/run-tests.ps1
#>
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$script = Join-Path (Join-Path $root 'scripts') 'notify.ps1'
$hostExe = (Get-Process -Id $PID).Path
$work = Join-Path ([System.IO.Path]::GetTempPath()) ('task-notifier-tests-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)

$script:Passed = 0
$script:Failed = 0

function Assert {
    param([bool]$Condition, [string]$Name, [string]$Detail = '')
    if ($Condition) {
        $script:Passed++
        Write-Host "  PASS  $Name" -ForegroundColor Green
    } else {
        $script:Failed++
        Write-Host "  FAIL  $Name $Detail" -ForegroundColor Red
    }
}

function Clear-Options {
    Get-ChildItem env: | Where-Object { $_.Name -like 'CLAUDE_PLUGIN_OPTION_*' } |
        ForEach-Object { Remove-Item -LiteralPath ("env:" + $_.Name) }
}

function Invoke-Hook {
    # Pipes $Json to notify.ps1 on stdin, the way Claude Code runs the hook.
    param([string]$HookEvent, [string]$Json, [string]$DataDir, [string[]]$Extra = @())
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $hostExe
    $argList = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $script, '-DataDir', $DataDir, '-DryRun')
    if ($HookEvent) { $argList += @('-HookEvent', $HookEvent) }
    $argList += $Extra
    $psi.Arguments = ($argList | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $utf8
    $proc = [System.Diagnostics.Process]::Start($psi)
    if ($null -ne $Json) {
        $bytes = $utf8.GetBytes($Json)
        $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    }
    $proc.StandardInput.Close()
    $out = $proc.StandardOutput.ReadToEnd()
    $err = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    return [PSCustomObject]@{ ExitCode = $proc.ExitCode; Out = $out.Trim(); Err = $err.Trim() }
}

function Get-Result {
    param($Run)
    $lines = @($Run.Out -split "`r?`n" | Where-Object { $_.Trim().StartsWith('{') })
    if ($lines.Count -eq 0) { return $null }
    return ($lines[$lines.Count - 1] | ConvertFrom-Json)
}

function Get-ToastTexts {
    param([string]$Xml)
    $doc = New-Object System.Xml.XmlDocument
    $doc.LoadXml($Xml)
    return @($doc.SelectNodes('//text') | ForEach-Object { $_.InnerText })
}

function New-HookJson {
    param([hashtable]$Fields)
    return ((New-Object PSObject -Property $Fields) | ConvertTo-Json -Compress -Depth 5)
}

function New-DataDir {
    $d = Join-Path $work ([Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $d | Out-Null
    return $d
}

$winCwd = 'C:\Users\me\My Project'
$posixCwd = Join-Path $work 'repo'
New-Item -ItemType Directory -Path (Join-Path $posixCwd '.git') -Force | Out-Null
[System.IO.File]::WriteAllText((Join-Path (Join-Path $posixCwd '.git') 'HEAD'), "ref: refs/heads/feature/login`n")

try {
    Write-Host 'Script file'
    $bytes = [System.IO.File]::ReadAllBytes($script)
    Assert (@($bytes | Where-Object { $_ -gt 127 }).Count -eq 0) 'notify.ps1 is pure ASCII (safe for PowerShell 5.1 without BOM)'
    $tokens = $null; $parseErrors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($script, [ref]$tokens, [ref]$parseErrors)
    Assert (@($parseErrors).Count -eq 0) 'notify.ps1 parses without syntax errors' (@($parseErrors) -join '; ')

    Write-Host 'Prompt then Stop (complete toast)'
    Clear-Options
    $data = New-DataDir
    $sid = '11111111-aaaa-4bbb-8ccc-000000000001'
    $run = Invoke-Hook 'Prompt' (New-HookJson @{ session_id = $sid; cwd = $posixCwd; hook_event_name = 'UserPromptSubmit'; prompt = 'Refactor the **login** flow & add <tests> for "edge" cases' }) $data
    Assert ($run.ExitCode -eq 0) 'Prompt exits 0'
    $statePath = Join-Path (Join-Path $data 'sessions') ($sid + '.json')
    Assert (Test-Path $statePath) 'Prompt stores per-chat state'
    $state = [System.IO.File]::ReadAllText($statePath) | ConvertFrom-Json
    Assert ($state.label -eq 'Refactor the login flow & add <tests> for "edge" cases') 'Chat label is the first prompt without markdown' $state.label
    Assert ($state.started -gt 0) 'Start time recorded'

    $reply = '## Done' + "`n" + 'I refactored `auth.ts` and added 12 tests. ' + ('All green. ' * 30)
    $run = Invoke-Hook 'Stop' (New-HookJson @{ session_id = $sid; cwd = $posixCwd; hook_event_name = 'Stop'; stop_hook_active = $false; last_assistant_message = $reply }) $data
    Assert ($run.ExitCode -eq 0) 'Stop exits 0'
    $res = Get-Result $run
    Assert ($null -ne $res -and $res.shown) 'Stop produces a toast' $run.Out
    Assert ($res.tag -eq "done-$sid") 'Toast tag is unique per chat' $res.tag
    $texts = Get-ToastTexts $res.xml
    Assert ($texts[0] -like '*Task complete*repo (feature/login)*') 'Title has project and git branch' $texts[0]
    Assert ($texts[1] -eq 'Refactor the login flow & add <tests> for "edge" cases') 'Line 1 is the chat label (special characters survive XML)' $texts[1]
    Assert ($texts[2].StartsWith('Done I refactored auth.ts and added 12 tests.')) 'Line 2 is a clean reply preview' $texts[2]
    Assert ($texts[2].Length -le 140 -and $texts[2].EndsWith([string][char]0x2026)) 'Long reply is truncated with an ellipsis' ("len=" + $texts[2].Length)
    Assert ($texts[3] -match '^Took \d+s$') 'Attribution shows the duration' $texts[3]
    Assert ($res.xml -like '*launch="vscode://file/*repo"*') 'Clicking opens the project in VS Code' $res.launch
    Assert ($res.xml -like '*ms-winsoundevent:Notification.Default*') 'Default sound'
    $state = [System.IO.File]::ReadAllText($statePath) | ConvertFrom-Json
    Assert ($state.started -eq 0) 'Start time cleared after completion'

    Write-Host 'Parallel chats'
    $sid2 = '22222222-aaaa-4bbb-8ccc-000000000002'
    [void](Invoke-Hook 'Prompt' (New-HookJson @{ session_id = $sid2; cwd = $winCwd; prompt = 'Write docs' }) $data)
    $res2 = Get-Result (Invoke-Hook 'Stop' (New-HookJson @{ session_id = $sid2; cwd = $winCwd; last_assistant_message = 'Docs written.' }) $data)
    Assert ($res2.tag -eq "done-$sid2" -and $res2.tag -ne $res.tag) 'Second chat gets its own toast tag'
    Assert ((Get-ToastTexts $res2.xml)[0] -like '*Task complete*My Project') 'Windows path gives the right project name' (Get-ToastTexts $res2.xml)[0]
    Assert ($res2.launch -eq 'vscode://file/C:/Users/me/My%20Project') 'Windows path becomes a valid vscode:// link' $res2.launch

    Write-Host 'Event auto-detection and unicode'
    $sid3 = '33333333-aaaa-4bbb-8ccc-000000000003'
    $uni = 'Fix the bug ' + [char]::ConvertFromUtf32(0x1F41B) + ' in ' + [string][char]0x0995 + [string][char]0x09BE + [string][char]0x099C
    [void](Invoke-Hook '' (New-HookJson @{ session_id = $sid3; cwd = $posixCwd; hook_event_name = 'UserPromptSubmit'; prompt = $uni }) $data)
    $res3 = Get-Result (Invoke-Hook '' (New-HookJson @{ session_id = $sid3; cwd = $posixCwd; hook_event_name = 'Stop' }) $data)
    Assert ($null -ne $res3 -and $res3.kind -eq 'done') 'hook_event_name is used when -Event is not given'
    Assert ((Get-ToastTexts $res3.xml)[1] -eq $uni) 'Emoji and non-Latin text are preserved' (Get-ToastTexts $res3.xml)[1]

    Write-Host 'Chat title from transcript'
    $transcript = Join-Path $work 'transcript.jsonl'
    $tl = @(
        '{"type":"user","message":{"content":"hi"}}',
        '{"type":"ai-title","aiTitle":"Generated title","sessionId":"x"}',
        '{"type":"custom-title","customTitle":"My renamed chat","sessionId":"x"}'
    )
    [System.IO.File]::WriteAllLines($transcript, [string[]]$tl, $utf8)
    $res4 = Get-Result (Invoke-Hook 'Stop' (New-HookJson @{ session_id = 'title-test'; cwd = $posixCwd; transcript_path = $transcript; last_assistant_message = 'ok' }) $data)
    Assert ((Get-ToastTexts $res4.xml)[1] -eq 'My renamed chat') 'Renamed chat title wins over generated title'


    Write-Host 'Fallback when the Prompt hook has not run yet (race with fast replies)'
    $now = [DateTime]::UtcNow
    $t1 = $now.AddMinutes(-30).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $t2 = $now.AddSeconds(-95).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $t3 = $now.AddSeconds(-60).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $transcript2 = Join-Path $work 'transcript2.jsonl'
    $tl2 = @(
        ('{"type":"user","message":{"role":"user","content":"<command-name>/clear</command-name>"},"promptId":"p0","timestamp":"' + $t1 + '"}'),
        ('{"type":"user","message":{"role":"user","content":"Set up **CI** for the repo"},"promptId":"p1","timestamp":"' + $t1 + '"}'),
        ('{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]},"timestamp":"' + $t1 + '"}'),
        ('{"type":"user","message":{"role":"user","content":[{"type":"text","text":"Now add caching"}]},"promptId":"p2","timestamp":"' + $t2 + '"}'),
        ('{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"done"}]},"promptId":"p2","timestamp":"' + $t3 + '"}')
    )
    [System.IO.File]::WriteAllLines($transcript2, [string[]]$tl2, $utf8)
    $resF = Get-Result (Invoke-Hook 'Stop' (New-HookJson @{ session_id = 'race'; cwd = $posixCwd; transcript_path = $transcript2; prompt_id = 'p2'; last_assistant_message = 'Caching added.' }) $data)
    $tF = Get-ToastTexts $resF.xml
    Assert ($tF[1] -eq 'Set up CI for the repo') 'Chat label falls back to the first real prompt in the transcript' $tF[1]
    # The right prompt is 95s old, the wrong one 30m: allow for slow hook start-up (pwsh 7).
    Assert ($tF[3] -match '^Took [1-5]m \d+s$') 'Duration falls back to the prompt timestamp (prompt_id match, tool results ignored)' $tF[3]
    $resG = Get-Result (Invoke-Hook 'Stop' (New-HookJson @{ session_id = 'race2'; cwd = $posixCwd; transcript_path = $transcript2; last_assistant_message = 'x' }) $data)
    Assert ((Get-ToastTexts $resG.xml)[3] -match '^Took [1-5]m \d+s$') 'Without prompt_id the latest real prompt is used' (Get-ToastTexts $resG.xml)[3]
    $staleStart = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - 3600
    [System.IO.File]::WriteAllText((Join-Path (Join-Path $data 'sessions') 'stale.json'), ('{"label":"x","last_prompt":"x","started":' + $staleStart + ',"prompts":1}'))
    $resS = Get-Result (Invoke-Hook 'Stop' (New-HookJson @{ session_id = 'stale'; cwd = $posixCwd; transcript_path = $transcript2; prompt_id = 'p2'; last_assistant_message = 'x' }) $data)
    Assert ((Get-ToastTexts $resS.xml)[3] -match '^Took [12]m \d+s$') 'A stale start time from a lost race does not beat the transcript' (Get-ToastTexts $resS.xml)[3]
    $t4 = [DateTime]::UtcNow.AddSeconds(-20).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')   # fresh: the wrong answer is >= 95s
    $transcript3 = Join-Path $work 'transcript3.jsonl'
    $tl3 = $tl2 + @(
        ('{"type":"user","message":{"role":"user","content":"<command-message>review</command-message>"},"promptId":"p3","timestamp":"' + $t4 + '"}'),
        ('{"type":"user","message":{"role":"user","content":[{"type":"text","text":"Skill body"}]},"isMeta":true,"promptId":"p3","timestamp":"' + $t4 + '"}')
    )
    [System.IO.File]::WriteAllLines($transcript3, [string[]]$tl3, $utf8)
    $resC = Get-Result (Invoke-Hook 'Stop' (New-HookJson @{ session_id = 'slash'; cwd = $posixCwd; transcript_path = $transcript3; prompt_id = 'p3'; last_assistant_message = 'x' }) $data)
    Assert ((Get-ToastTexts $resC.xml)[3] -match '^Took [2-5]\ds$') 'A slash-command turn counts from its own start, not the last typed prompt' (Get-ToastTexts $resC.xml)[3]

    Write-Host 'Background agents (wait_for_agents)'
    $agentStatePath = Join-Path (Join-Path $data 'sessions') 'agents.json'
    $userStart = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - 300
    [System.IO.File]::WriteAllText($agentStatePath, ('{"label":"Research libs","last_prompt":"Research libs","started":' + $userStart + ',"prompts":1}'))
    $historyPath = Join-Path $data 'history.jsonl'
    $running = '[{"id":"a1","type":"subagent","status":"running","description":"research"}]'
    $resOff = Get-Result (Invoke-Hook 'Stop' ('{"session_id":"agents-off","cwd":"x","background_tasks":' + $running + '}') $data)
    Assert ($resOff.shown) 'Option off: a toast even while agents still run (old behaviour kept)'
    $historyBefore = @([System.IO.File]::ReadAllLines($historyPath)).Count
    $env:CLAUDE_PLUGIN_OPTION_wait_for_agents = 'true'
    $resW = Get-Result (Invoke-Hook 'Stop' ('{"session_id":"agents","cwd":"x","background_tasks":' + $running + '}') $data)
    Assert (-not $resW.shown -and $resW.skipped -like 'waiting for 1 background agent*') 'Option on: no toast while an agent is still running' $resW.skipped
    $kept = [System.IO.File]::ReadAllText($agentStatePath) | ConvertFrom-Json
    Assert ($kept.started -eq $userStart -and @([System.IO.File]::ReadAllLines($historyPath)).Count -eq $historyBefore) 'Skipped turn keeps the start time and writes no history'
    [void](Invoke-Hook 'Prompt' '{"session_id":"agents","cwd":"x","prompt":"<task-notification>\n<task-id>a1</task-id>"}' $data)
    $kept = [System.IO.File]::ReadAllText($agentStatePath) | ConvertFrom-Json
    Assert ($kept.started -eq $userStart -and $kept.last_prompt -eq 'Research libs') 'An agent reporting back does not count as a new prompt'
    $t5 = $now.AddSeconds(-10).ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $transcript4 = Join-Path $work 'transcript4.jsonl'
    [System.IO.File]::WriteAllLines($transcript4, [string[]]@(
        ('{"type":"user","message":{"role":"user","content":"<task-notification>\n<task-id>a1</task-id>"},"promptId":"r1","timestamp":"' + $t5 + '"}')
    ), $utf8)
    $tJson = ($transcript4 | ConvertTo-Json)
    $resD = Get-Result (Invoke-Hook 'Stop' ('{"session_id":"agents","cwd":"x","prompt_id":"r1","transcript_path":' + $tJson + ',"background_tasks":[],"last_assistant_message":"All three done."}') $data)
    Assert ($resD.shown -and (Get-ToastTexts $resD.xml)[3] -match '^Took [45]m \d+s$') 'Last agent done: one toast, timed from your prompt' ((Get-ToastTexts $resD.xml) -join '|')
    $agentA = '[{"id":"A","type":"subagent","status":"running"}]'
    [void](Invoke-Hook 'Prompt' '{"session_id":"two","cwd":"x","prompt":"Start long research"}' $data)
    $r1 = Get-Result (Invoke-Hook 'Stop' ('{"session_id":"two","cwd":"x","background_tasks":' + $agentA + '}') $data)
    Assert (-not $r1.shown) 'Prompt 1 starts agent A: no toast yet'
    [void](Invoke-Hook 'Prompt' '{"session_id":"two","cwd":"x","prompt":"Quick refactor"}' $data)
    $r2 = Get-Result (Invoke-Hook 'Stop' ('{"session_id":"two","cwd":"x","background_tasks":' + $agentA + '}') $data)
    Assert ($r2.shown) 'Prompt 2 starts no agent: toast even though agent A from prompt 1 still runs' $r2.skipped
    [void](Invoke-Hook 'Prompt' '{"session_id":"two","cwd":"x","prompt":"Start one more"}' $data)
    $r3 = Get-Result (Invoke-Hook 'Stop' '{"session_id":"two","cwd":"x","background_tasks":[{"id":"A","type":"subagent"},{"id":"C","type":"subagent"}]}' $data)
    Assert (-not $r3.shown -and $r3.skipped -like 'waiting for 1 *') 'Prompt 3 starts agent C: waits for C only' $r3.skipped
    $resSh = Get-Result (Invoke-Hook 'Stop' '{"session_id":"agents-shell","cwd":"x","background_tasks":[{"id":"b1","type":"shell","status":"running","command":"npm run dev"}]}' $data)
    Assert ($resSh.shown) 'Option on: a running background shell (dev server) does not block the toast'
    Clear-Options

    Write-Host 'Git submodule'
    $super = Join-Path $work 'super'
    # Forward slashes work on Windows and on pwsh for macOS/Linux.
    New-Item -ItemType Directory -Path (Join-Path $super '.git/modules/sub'), (Join-Path $super 'sub') -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $super '.git/HEAD'), "ref: refs/heads/main`n")
    [System.IO.File]::WriteAllText((Join-Path $super '.git/modules/sub/HEAD'), "ref: refs/heads/sub-branch`n")
    [System.IO.File]::WriteAllText((Join-Path $super 'sub/.git'), "gitdir: ../.git/modules/sub`n")
    $resM = Get-Result (Invoke-Hook 'Stop' (New-HookJson @{ session_id = 'submodule'; cwd = (Join-Path $super 'sub') }) $data)
    Assert ((Get-ToastTexts $resM.xml)[0] -like '*sub (sub-branch)') 'A submodule shows its own branch, not the parent repo''s' (Get-ToastTexts $resM.xml)[0]

    Write-Host 'Options'
    $env:CLAUDE_PLUGIN_OPTION_min_seconds = '60'
    [void](Invoke-Hook 'Prompt' (New-HookJson @{ session_id = 'quick'; cwd = $posixCwd; prompt = 'quick one' }) $data)
    $res5 = Get-Result (Invoke-Hook 'Stop' (New-HookJson @{ session_id = 'quick'; cwd = $posixCwd }) $data)
    Assert (-not $res5.shown -and $res5.skipped -like 'shorter than*') 'min_seconds skips quick tasks' $res5.skipped
    Clear-Options

    $env:CLAUDE_PLUGIN_OPTION_notify_on_complete = 'false'
    $res6 = Get-Result (Invoke-Hook 'Stop' (New-HookJson @{ session_id = 'off'; cwd = $posixCwd }) $data)
    Assert (-not $res6.shown -and $res6.skipped -eq 'disabled') 'notify_on_complete=false disables completion toasts'
    Clear-Options

    $env:CLAUDE_PLUGIN_OPTION_sound = 'Silent'
    $env:CLAUDE_PLUGIN_OPTION_click_opens = 'none'
    $env:CLAUDE_PLUGIN_OPTION_show_reply_preview = 'false'
    [void](Invoke-Hook 'Prompt' (New-HookJson @{ session_id = 'opts'; cwd = $posixCwd; prompt = 'first' }) $data)
    [void](Invoke-Hook 'Prompt' (New-HookJson @{ session_id = 'opts'; cwd = $posixCwd; prompt = 'second prompt' }) $data)
    $res7 = Get-Result (Invoke-Hook 'Stop' (New-HookJson @{ session_id = 'opts'; cwd = $posixCwd; last_assistant_message = 'secret reply' }) $data)
    Assert ($res7.xml -like '*<audio silent="true"/>*') 'Silent sound option'
    Assert ($res7.xml -notlike '*launch=*' -and $res7.xml -notlike '*<actions>*') 'click_opens=none removes the click action'
    $t7 = Get-ToastTexts $res7.xml
    Assert (($t7 -join '|') -notlike '*secret reply*' -and $t7[2] -eq 'second prompt') 'Reply preview can be turned off (shows latest prompt instead)' ($t7 -join '|')
    Clear-Options

    $env:CLAUDE_PLUGIN_OPTION_click_opens = 'cursor'
    $res8 = Get-Result (Invoke-Hook 'Stop' (New-HookJson @{ session_id = 'cur'; cwd = $winCwd }) $data)
    Assert ($res8.launch -eq 'cursor://file/C:/Users/me/My%20Project') 'click_opens=cursor uses the cursor:// scheme' $res8.launch
    Clear-Options

    Write-Host 'Attention and errors'
    $res9 = Get-Result (Invoke-Hook 'Attention' (New-HookJson @{ session_id = $sid; cwd = $posixCwd; hook_event_name = 'Notification'; notification_type = 'permission_prompt'; message = 'Claude needs your permission to use Bash' }) $data)
    $t9 = Get-ToastTexts $res9.xml
    Assert ($res9.tag -eq "attn-$sid") 'Attention toast has its own per-chat tag'
    Assert ($t9[0] -like '*Approval needed*repo') 'Permission prompt title' $t9[0]
    Assert ($t9[1] -eq 'Claude needs your permission to use Bash') 'Permission message shown'
    Assert ($res9.xml -like '*duration="long"*') 'Attention toast stays on screen longer'

    $res10 = Get-Result (Invoke-Hook 'Attention' (New-HookJson @{ session_id = $sid; cwd = $posixCwd; notification_type = 'idle_prompt'; message = 'Claude is waiting for your input' }) $data)
    Assert (-not $res10.shown -and $res10.skipped -like 'ignored type*') 'idle_prompt does not duplicate the completion toast'

    $res11 = Get-Result (Invoke-Hook 'Error' (New-HookJson @{ session_id = $sid; cwd = $posixCwd; hook_event_name = 'StopFailure'; error = 'rate_limit'; error_details = 'Resets at 5pm' }) $data)
    $t11 = Get-ToastTexts $res11.xml
    Assert ($t11[0] -like '*Task stopped*repo') 'Error toast title' $t11[0]
    Assert ($t11[1] -eq 'Usage or rate limit reached: Resets at 5pm') 'Error is explained in plain words' $t11[1]
    $res12 = Get-Result (Invoke-Hook 'Error' (New-HookJson @{ session_id = $sid; cwd = $posixCwd; error = 'authentication_failed'; last_assistant_message = 'Invalid API key' }) $data)
    Assert ((Get-ToastTexts $res12.xml)[1] -eq 'Sign-in expired or failed: Invalid API key') 'Error details fall back to Claude''s last message' (Get-ToastTexts $res12.xml)[1]

    Write-Host 'Robustness'
    $run = Invoke-Hook 'Stop' '{ this is not json' $data
    Assert ($run.ExitCode -eq 0) 'Malformed input never fails the hook (exit 0)'
    $log = [System.IO.File]::ReadAllText((Join-Path $data 'notifier.log'))
    Assert ($log -like '*ERROR Stop*') 'Malformed input is logged to notifier.log'
    $run = Invoke-Hook 'Stop' '' $data
    Assert ($run.ExitCode -eq 0) 'Empty input exits 0'
    $run = Invoke-Hook 'Stop' (New-HookJson @{ session_id = 'x' }) $data
    $r = Get-Result $run
    Assert ($run.ExitCode -eq 0 -and $r.shown) 'Missing fields still give a sensible toast'

    Write-Host 'History'
    $run = Invoke-Hook '' '' $data @('-History', '-Days', '1')
    Assert ($run.ExitCode -eq 0 -and $run.Out -match '\d+ completed, 2 errors') 'History summarises completed tasks and errors' ($run.Out -split "`n")[0]
    Assert ($run.Out -like '*Per project:*repo:*') 'History groups time per project'

    Write-Host 'Data folder when run from Claude''s shell (no CLAUDE_PLUGIN_DATA)'
    $fakeHome = Join-Path $work 'home'
    $pluginData = Join-Path $fakeHome '.claude/plugins/data/task-notifier-claude-code-notifier'
    New-Item -ItemType Directory -Path $pluginData -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $pluginData 'history.jsonl'), ('{"time":"' + [DateTime]::UtcNow.ToString('o') + '","event":"complete","project":"found-it","duration_s":5}' + "`n"))
    $savedProfile = $env:USERPROFILE; $savedHome = $env:HOME
    try {
        $env:USERPROFILE = $fakeHome; $env:HOME = $fakeHome
        $run = Invoke-Hook '' '' '${CLAUDE_PLUGIN_DATA}' @('-History', '-Days', '1')
        Assert ($run.Out -match '1 completed' -and $run.Out -like '*found-it*') 'History finds the plugin data folder when the path was not filled in' ($run.Out -split "`n")[0]
    } finally {
        $env:USERPROFILE = $savedProfile; $env:HOME = $savedHome
    }

    Write-Host 'Self-test command'
    $testData = New-DataDir
    $run = Invoke-Hook '' '' $testData @('-Test')
    $r = Get-Result $run
    Assert ($r.shown -and (Get-ToastTexts $r.xml)[1] -eq 'Task Notifier self-test') '-Test builds a sample toast'
    Assert ((Get-ToastTexts $r.xml)[3] -like 'Took 1m 2*s') '-Test sample shows a duration' (Get-ToastTexts $r.xml)[3]
    Assert (-not (Test-Path (Join-Path $testData 'history.jsonl'))) '-Test does not add a fake task to the history'

    Write-Host 'Install script (on a temporary settings.json)'
    $installer = Join-Path (Join-Path $root 'scripts') 'install.ps1'
    $settingsFile = Join-Path $work 'settings.json'
    [System.IO.File]::WriteAllText($settingsFile, '{"permissions":{"allow":["Bash(git:*)"],"deny":[]},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo hi"}]}]},"enabledPlugins":{"other@m":true}}', $utf8)
    foreach ($mode in @('install', 'uninstall')) {
        $installArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $installer, '-SettingsPath', $settingsFile)
        if ($mode -eq 'uninstall') { $installArgs += '-Uninstall' }
        $null = & $hostExe @installArgs
        Assert ($LASTEXITCODE -eq 0) "$mode exits 0"
        $s = [System.IO.File]::ReadAllText($settingsFile) | ConvertFrom-Json
        $ours = $null -ne $s.enabledPlugins.PSObject.Properties['task-notifier@claude-code-notifier']
        Assert ($ours -eq ($mode -eq 'install')) "$mode sets the plugin entry correctly"
        Assert ($s.permissions.allow -is [array] -and $s.permissions.allow[0] -eq 'Bash(git:*)' -and $s.permissions.deny -is [array] -and
            $s.hooks.Stop[0].hooks[0].command -eq 'echo hi' -and $s.enabledPlugins.'other@m' -eq $true) "$mode keeps the rest of settings.json intact" ([System.IO.File]::ReadAllText($settingsFile))
    }
} finally {
    Clear-Options
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host ("{0} passed, {1} failed" -f $script:Passed, $script:Failed)
if ($script:Failed -gt 0) { exit 1 }
exit 0
