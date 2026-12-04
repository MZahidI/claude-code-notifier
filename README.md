# Task Notifier for Claude Code

Native Windows toast notifications (bottom-right corner, like any other Windows app) when Claude finishes a task, needs your approval, or stops with an error. It works for the Claude Code VS Code extension and the Claude Code CLI, and it works per chat: every conversation gets its own notification, so several chats running in parallel never overwrite each other.

![icon](assets/icon.png)

## What you get

| When | Toast |
|---|---|
| Claude finishes a prompt | **Task complete · my-app (main)**, the chat title, a preview of Claude's reply, and how long it took |
| Claude waits for a permission approval or asks you a question | **Approval needed · my-app**, with the request, stays on screen longer |
| A turn stops because of an error (rate limit, overload, sign-in) | **Task stopped · my-app**, with the reason in plain words |

Clicking a toast (or its **Open project** button) brings that project's VS Code window to the front. When a chat finishes, its pending "Approval needed" toast is cleared from the Action Center automatically.

Extras, all optional: a minimum task duration so quick answers stay quiet, skip the toast when you are already looking at that window, sound choice, phone push through the free [ntfy](https://ntfy.sh) app, and a local task history with the `/task-notifier:history` command.

## Requirements

- Windows 10 or 11 (uses the built-in Windows PowerShell 5.1, nothing to install)
- Claude Code with plugin support: the VS Code extension or the CLI, version 2.1 or newer

## Install

The VS Code extension does not offer the interactive `/plugin` command ("/plugin isn't available in this environment"), so use the install script. It needs nothing else installed.

1. Extract the zip to a permanent folder, for example `D:\Tools\task-notifier`. Claude loads the plugin from this folder, so do not delete or move it afterwards (if you move it, run the install script again).
2. Open PowerShell and run the install script from that folder:

   ```powershell
   powershell -ExecutionPolicy Bypass -File D:\Tools\task-notifier\scripts\install.ps1
   ```

   It adds the plugin to your Claude Code user settings (`%USERPROFILE%\.claude\settings.json`), keeps everything else in that file, and writes a backup next to it first. It also unblocks the downloaded files.
3. Reload VS Code: `Ctrl+Shift+P` then **Developer: Reload Window** (or close and reopen VS Code).
4. Open a **new** Claude chat and send any prompt. A toast appears when Claude finishes. You can also type `/task-notifier:test` for a sample toast.

Check that Windows toasts work at all, without Claude:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File D:\Tools\task-notifier\scripts\notify.ps1 -Test
```

### Alternative: Claude Code CLI

If you have the `claude` command in a terminal, these do the same as the install script (the CLI and the VS Code extension share the same settings):

```
claude plugin marketplace add D:\Tools\task-notifier
claude plugin install task-notifier@task-notifier-local
```

### Manual setup

Add these entries to `%USERPROFILE%\.claude\settings.json` (merge them with what is already there; note the doubled backslashes):

```json
{
  "extraKnownMarketplaces": {
    "task-notifier-local": {
      "source": { "source": "directory", "path": "D:\\Tools\\task-notifier" }
    }
  },
  "enabledPlugins": {
    "task-notifier@task-notifier-local": true
  }
}
```

## Settings

Every option has a sensible default, so you can skip this. To change options, add a `pluginConfigs` entry to `%USERPROFILE%\.claude\settings.json` and reload VS Code, for example:

```json
"pluginConfigs": {
  "task-notifier@task-notifier-local": {
    "options": { "min_seconds": 20, "sound": "IM", "skip_when_focused": true }
  }
}
```

In the Claude Code CLI you can also use `/plugin configure task-notifier@task-notifier-local`.

| Option | Default | What it does |
|---|---|---|
| `notify_on_complete` | true | Toast when a prompt finishes |
| `notify_on_attention` | true | Toast when Claude needs an approval or an answer |
| `notify_on_error` | true | Toast when a turn stops with an error |
| `min_seconds` | 0 | Only notify about tasks that took at least this many seconds (try 20) |
| `wait_for_agents` | false | When a prompt starts background agents, show one toast when the last one finishes instead of one each time an agent reports back |
| `skip_when_focused` | false | No toast when that project's editor window is already active |
| `sound` | Default | Default, IM, Mail, Reminder, SMS or Silent |
| `click_opens` | auto | Editor to open on click: auto, vscode, vscode-insiders, cursor, windsurf, vscodium or none |
| `show_reply_preview` | true | Show the start of Claude's reply (turn off on shared screens) |
| `sender` | Claude Code | Name on the toast. Switch to "Windows PowerShell" only if toasts never appear |
| `phone_push` | empty | ntfy topic (or full URL of your own ntfy server) to also push to your phone |
| `keep_history` | true | Keep a local log for `/task-notifier:history` |

### Phone push

Install the ntfy app on your phone, subscribe to a long, hard-to-guess topic name (for example `claude-tasks-7f3k9q2m`), and put the same name in `phone_push`. Anyone who knows the topic name can read the messages on ntfy.sh, so use a random name or your own ntfy server, and consider turning off `show_reply_preview`.

## Commands

- `/task-notifier:test` sends a sample toast and helps you fix it if nothing shows up.
- `/task-notifier:history [days]` summarises what Claude finished today (or in the last N days): number of tasks, time spent per project, errors.

## How it works

The plugin registers four Claude Code hooks in `hooks/hooks.json`. Each one runs `scripts/notify.ps1` in the background (`async`), so Claude is never slowed down.

- `UserPromptSubmit` stores when the prompt started and what it said, per chat, in the plugin's data folder.
- `Stop` builds the "Task complete" toast. The chat title comes from the transcript (your rename, or the generated title VS Code shows); if the prompt hook has not finished yet, the start time and first prompt are also recovered from the transcript.
- `Notification` builds the "Approval needed" toast (the repeated "waiting for input" reminder is ignored because the completion toast already covers it).
- `StopFailure` builds the error toast.

Toasts are tagged with the chat's session id. That is what keeps parallel chats separate and lets a new toast from the same chat replace the old one in the Action Center.

The first time it runs, the script registers a small notification identity for the current user (`HKCU\Software\Classes\AppUserModelId\ClaudeCode.TaskNotifier`) so the toasts are shown under the name "Claude Code" with the plugin icon, and so you can control them in Windows Settings > System > Notifications. No admin rights are needed.

Data folder: `%USERPROFILE%\.claude\plugins\data\task-notifier-task-notifier-local\` with `sessions\` (per-chat state, cleaned after 14 days), `history.jsonl` and `notifier.log`.

## Troubleshooting

- **No toast at all:** check that Do Not Disturb / Focus is off and that "Claude Code" (or "Windows PowerShell") is allowed in Settings > System > Notifications. Then look at `notifier.log` in the data folder.
- **Still nothing:** set `sender` to "Windows PowerShell". Some locked-down machines only allow toasts from registered apps.
- **The test toast works but completion toasts do not:** run the install script again, reload VS Code, and start a new chat (existing chats keep the old setup). If you only use one-shot `claude -p` runs in a terminal, the process exits before the background hook finishes; in that case change `"async": true` to `false` for the `Stop` hook in `hooks/hooks.json`.
- **Clicking opens the wrong editor:** set `click_opens` explicitly.
- **Too many toasts:** raise `min_seconds` or turn on `skip_when_focused`. If one prompt gives a toast for every background agent, turn on `wait_for_agents`.

## Development

Run the test suite (it uses a dry-run mode, so no real toasts appear):

```powershell
powershell -ExecutionPolicy Bypass -File tests\run-tests.ps1
```

It also runs on PowerShell 7 on macOS or Linux (`pwsh -File tests/run-tests.ps1`). `scripts/notify.ps1` is kept ASCII-only and Windows PowerShell 5.1 compatible on purpose: the Windows toast API is not available in PowerShell 7.

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File D:\Tools\task-notifier\scripts\install.ps1 -Uninstall
```

Then reload VS Code. With the CLI: `claude plugin uninstall task-notifier@task-notifier-local` and `claude plugin marketplace remove task-notifier-local`.

Optionally delete the data folder and the registry key `HKCU\Software\Classes\AppUserModelId\ClaudeCode.TaskNotifier`.

## Ideas for later

- Daily summary toast at a set time
- Slack or Microsoft Teams message when a long task finishes
- Running total of tokens and cost per chat
- Read the result aloud with Windows text-to-speech
- macOS (Notification Center) and Linux (`notify-send`) support

## License

MIT, see [LICENSE](LICENSE).
