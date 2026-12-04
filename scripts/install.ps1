<#
.SYNOPSIS
    For development: makes Claude Code load Task Notifier from this working copy
    (or removes it again). Normal users install from GitHub instead, see README.

.DESCRIPTION
    Adds two entries to your Claude Code user settings
    (%USERPROFILE%\.claude\settings.json), which the VS Code extension and the CLI share:

      extraKnownMarketplaces.claude-code-notifier  -> this folder
      enabledPlugins."task-notifier@claude-code-notifier" = true

    It uses the same marketplace name as the GitHub install, so it replaces that
    source with this folder; put the GitHub entry back (README) to return.
    Everything else in settings.json is kept, and a backup is written next to it first.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\install.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\install.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [string]$SettingsPath = '',
    [switch]$Uninstall
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$marketplaceName = 'claude-code-notifier'
$pluginId = 'task-notifier@claude-code-notifier'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Set-Member {
    param($Object, [string]$Name, $Value)
    Add-Member -InputObject $Object -NotePropertyName $Name -NotePropertyValue $Value -Force
}

function Get-ObjectMember {
    # Returns the object stored under $Name, creating an empty one when missing.
    param($Object, [string]$Name)
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value -or $prop.Value -isnot [System.Management.Automation.PSCustomObject]) {
        Set-Member $Object $Name (New-Object PSObject)
    }
    return $Object.PSObject.Properties[$Name].Value
}

try {
    $pluginDir = (Resolve-Path -LiteralPath (Split-Path -Parent $PSScriptRoot)).ProviderPath
    if (-not (Test-Path -LiteralPath (Join-Path $pluginDir '.claude-plugin\marketplace.json'))) {
        throw "Could not find .claude-plugin\marketplace.json in $pluginDir. Run this script from the extracted task-notifier folder."
    }

    if (-not $SettingsPath) {
        $homeDir = $env:USERPROFILE
        if (-not $homeDir) { $homeDir = $HOME }
        $SettingsPath = Join-Path (Join-Path $homeDir '.claude') 'settings.json'
    }
    $settingsDir = Split-Path -Parent $SettingsPath
    if (-not (Test-Path -LiteralPath $settingsDir)) { New-Item -ItemType Directory -Path $settingsDir -Force | Out-Null }

    $settings = New-Object PSObject
    if (Test-Path -LiteralPath $SettingsPath) {
        $raw = [System.IO.File]::ReadAllText($SettingsPath, $utf8NoBom)
        if ($raw.Trim()) {
            try {
                $settings = $raw | ConvertFrom-Json
            } catch {
                throw "settings.json is not plain JSON (it may contain comments or a typo), so it was not changed: $SettingsPath. Fix it or add the entries by hand (see README)."
            }
            $backup = '{0}.bak-{1}' -f $SettingsPath, (Get-Date -Format 'yyyyMMdd-HHmmss')
            Copy-Item -LiteralPath $SettingsPath -Destination $backup
            Write-Output "Backup written: $backup"
        }
    }

    $marketplaces = Get-ObjectMember $settings 'extraKnownMarketplaces'
    $enabled = Get-ObjectMember $settings 'enabledPlugins'

    if ($Uninstall) {
        $marketplaces.PSObject.Properties.Remove($marketplaceName)
        $enabled.PSObject.Properties.Remove($pluginId)
    } else {
        $source = New-Object PSObject
        Set-Member $source 'source' 'directory'
        Set-Member $source 'path' $pluginDir
        $entry = New-Object PSObject
        Set-Member $entry 'source' $source
        Set-Member $marketplaces $marketplaceName $entry
        Set-Member $enabled $pluginId $true
    }

    # Windows PowerShell 5.1 can serialise arrays as {"value":[...],"Count":n} because of
    # extra type data on System.Array; removing it for this process keeps arrays intact.
    Remove-TypeData -TypeName System.Array -ErrorAction SilentlyContinue
    $json = $settings | ConvertTo-Json -Depth 64
    $json | ConvertFrom-Json | Out-Null   # sanity check before writing
    [System.IO.File]::WriteAllText($SettingsPath, $json, $utf8NoBom)

    if ($Uninstall) {
        Write-Output "Task Notifier removed from $SettingsPath"
        Write-Output 'Reload VS Code (Ctrl+Shift+P > "Developer: Reload Window") to finish.'
        return
    }

    if ($env:OS -eq 'Windows_NT') {
        Get-ChildItem -LiteralPath $pluginDir -Recurse -File | Unblock-File -ErrorAction SilentlyContinue
    }

    Write-Output "Task Notifier registered in $SettingsPath"
    Write-Output "Plugin folder: $pluginDir (keep it there; Claude loads the plugin from this folder)"
    Write-Output ''
    Write-Output 'Next steps:'
    Write-Output '  1. Reload VS Code: Ctrl+Shift+P > "Developer: Reload Window" (or close and reopen VS Code).'
    Write-Output '  2. Open a NEW Claude chat and send any prompt. A toast appears when Claude finishes.'
    Write-Output '  3. Optional: type /task-notifier:test in the chat for a sample toast.'
} catch {
    Write-Output "Install failed: $($_.Exception.Message)"
    exit 1
}
