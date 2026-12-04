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

Extras, all optional: a minimum task duration so quick answers stay quiet, one toast per prompt even when it runs background agents, skip the toast when you are already looking at that window, sound choice, phone push through the free [ntfy](https://ntfy.sh) app, and a local task history with the `/task-notifier:history` command.

## Requirements

- Windows 10 or 11 (uses the built-in Windows PowerShell 5.1, nothing to install)
- Claude Code with plugin support: the VS Code extension or the CLI, version 2.1 or newer

## Install

Run these two commands in any terminal (PowerShell, Command Prompt or the VS Code terminal). They add the plugin to your Claude Code settings for you, so you do not edit any file:

```
claude plugin marketplace add MZahidI/claude-code-notifier
claude plugin install task-notifier@claude-code-notifier
```

Then:

1. Reload VS Code: `Ctrl+Shift+P` then **Developer: Reload Window** (or close and reopen VS Code). A running `claude` terminal session needs a restart too.
2. Open a **new** Claude chat and type `/task-notifier:test`. A sample toast appears in the bottom-right corner.

This works for the VS Code extension, the CLI and the desktop app: they all read the same settings (`%USERPROFILE%\.claude\settings.json`), so installing once installs everywhere. Want the panel too? See [Panel](#panel-optional).

### Manual setup (no `claude` command)

If the terminal says `claude` is not found, add the plugin to `%USERPROFILE%\.claude\settings.json` by hand (create the file if it does not exist). If the file already has `extraKnownMarketplaces` or `enabledPlugins`, add the lines inside the existing blocks instead of adding the blocks twice:

```json
{
  "extraKnownMarketplaces": {
    "claude-code-notifier": {
      "source": { "source": "github", "repo": "MZahidI/claude-code-notifier" },
      "autoUpdate": true
    }
  },
  "enabledPlugins": {
    "task-notifier@claude-code-notifier": true
  }
}
```

Then reload VS Code and test with `/task-notifier:test` as above.

## Update

The manual setup above turns on `"autoUpdate": true`, so Claude Code updates the plugin by itself when it starts. After the command install, updates are off by default for a marketplace like this one: turn them on by adding `"autoUpdate": true` to the `claude-code-notifier` entry in `settings.json` (as in the manual block), or update by hand from a terminal:

```
claude plugin marketplace update claude-code-notifier
claude plugin update task-notifier@claude-code-notifier
```

Then reload VS Code. What changed in each version is in [CHANGELOG.md](CHANGELOG.md).

## Settings

Every option has a sensible default, so you can skip this. To change options, add a `pluginConfigs` entry to `%USERPROFILE%\.claude\settings.json` and reload VS Code, for example:

```json
"pluginConfigs": {
  "task-notifier@claude-code-notifier": {
    "options": { "min_seconds": 20, "sound": "IM", "wait_for_agents": true }
  }
}
```

In the Claude Code CLI you can also use `/plugin configure task-notifier@claude-code-notifier`.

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
| `show_reply_preview` | true | Show the start of Claude's reply (turn off when you share your screen) |
| `sender` | Claude Code | Name on the toast. Switch to "Windows PowerShell" only if toasts never appear |
| `phone_push` | empty | ntfy topic (or full URL of your own ntfy server) to also push to your phone |
| `keep_history` | true | Keep a local log for `/task-notifier:history` |

### Sub-agents

When a prompt uses sub-agents, what you get depends on how Claude runs them:

| Sub-agents run | `wait_for_agents: false` (default) | `wait_for_agents: true` |
|---|---|---|
| In the foreground (Claude waits for them inside your turn) | One toast when the prompt is done | The same |
| In the background (your turn ends while they keep working) | A toast when your turn ends, then one each time an agent reports back | One toast when the last agent of that prompt finishes, timed from your prompt |

With `wait_for_agents` on:

- "Approval needed" toasts still show, also when an agent asks, because Claude cannot go on until you answer.
- Only agents count. A background shell such as a dev server never holds a toast back.
- Only agents started by that prompt count. If an agent from an earlier prompt is still running, your new prompt still gets its toast when it is done.

To get toasts only for finished prompts, approvals and errors, and none for each agent:

```json
"pluginConfigs": {
  "task-notifier@claude-code-notifier": {
    "options": { "wait_for_agents": true }
  }
}
```

### Privacy

Toasts show the start of Claude's reply, which can include code or file contents. Turn off `show_reply_preview` if you share your screen in meetings. Everything else stays on your machine, except phone push when you turn it on.

### Phone push

Install the ntfy app on your phone, subscribe to a long, hard-to-guess topic name (for example `claude-tasks-7f3k9q2m`), and put the same name in `phone_push`. Anyone who knows the topic name can read the messages on ntfy.sh, so use a random name or your own ntfy server, and turn off `show_reply_preview` if your replies may contain work code.

## Panel (optional)

A second plugin in this repo, `task-notifier-panel`, adds a pane you open with `/notifier`. It works in the CLI, the VS Code extension and the desktop app.

- **History:** today or the last 7 days: tasks done, errors, time per project and the last 8 tasks. It refreshes every 30 seconds while open.
- **Settings:** every Task Notifier option as a checkbox, a choice you click through, or -10/+10 buttons. A change is saved to `pluginConfigs` in `settings.json` and applies to the next toast. `phone_push` only shows whether it is set.

To install it, run one more command (after the two in [Install](#install)), then reload VS Code:

```
claude plugin install task-notifier-panel@claude-code-notifier
```

With the manual setup, add `"task-notifier-panel@claude-code-notifier": true` to `enabledPlugins` instead. The panel needs a Claude Code version with plugin panes ("mods"); on an older version the toasts keep working without it.

## Commands

- `/task-notifier:test` sends a sample toast and helps you fix it if nothing shows up.
- `/task-notifier:history [days]` summarises what Claude finished today (or in the last N days): number of tasks, time spent per project, errors.
- `/notifier` opens the panel, when `task-notifier-panel` is installed.

## How it works

The plugin registers four Claude Code hooks in `hooks/hooks.json`. Each one runs `scripts/notify.ps1` in the background (`async`), so Claude is never slowed down.

- `UserPromptSubmit` stores when the prompt started and what it said, per chat, in the plugin's data folder.
- `Stop` builds the "Task complete" toast. The chat title comes from the transcript (your rename, or the generated title VS Code shows); the start time comes from the transcript too, so it stays right for slash commands and very fast replies.
- `Notification` builds the "Approval needed" toast (the repeated "waiting for input" reminder is ignored because the completion toast already covers it).
- `StopFailure` builds the error toast.

Toasts are tagged with the chat's session id. That is what keeps parallel chats separate and lets a new toast from the same chat replace the old one in the Action Center.

The first time it runs, the script registers a small notification identity for the current user (`HKCU\Software\Classes\AppUserModelId\ClaudeCode.TaskNotifier`) so the toasts are shown under the name "Claude Code" with the plugin icon, and so you can control them in Windows Settings > System > Notifications. No admin rights are needed.

Data folder: `%USERPROFILE%\.claude\plugins\data\task-notifier-claude-code-notifier\` with `sessions\` (per-chat state, cleaned after 14 days), `history.jsonl` and `notifier.log`.

## Troubleshooting

- **`/task-notifier:test` is unknown:** run `claude plugin list` and check that `task-notifier@claude-code-notifier` is listed and enabled, then reload VS Code and open a new chat. With the manual setup, check the entries in `settings.json` (a missing comma makes Claude Code ignore the whole file).
- **No toast at all:** check that Do Not Disturb / Focus is off and that "Claude Code" (or "Windows PowerShell") is allowed in Settings > System > Notifications. Then look at `notifier.log` in the data folder.
- **Still nothing:** set `sender` to "Windows PowerShell". Some locked-down machines only allow toasts from registered apps.
- **The test toast works but completion toasts do not:** reload VS Code and start a new chat (existing chats keep the old setup). One-shot `claude -p` runs in a terminal exit before the background hook finishes, so they give no toast.
- **Clicking opens the wrong editor:** set `click_opens` explicitly.
- **Too many toasts:** raise `min_seconds` or turn on `skip_when_focused`. If one prompt gives a toast for every background agent, turn on `wait_for_agents`.

## Uninstall

From any terminal, then reload VS Code (with the manual setup, delete the entries you added to `settings.json` instead):

```
claude plugin uninstall task-notifier-panel@claude-code-notifier
claude plugin uninstall task-notifier@claude-code-notifier
claude plugin marketplace remove claude-code-notifier
```

Skip the first line if you never installed the panel.

Optionally delete the data folder and the registry key `HKCU\Software\Classes\AppUserModelId\ClaudeCode.TaskNotifier`.

## Development

Clone the repo, then point Claude Code at your working copy instead of GitHub (it replaces the GitHub entry; put the block from [Install](#install) back to return):

```powershell
git clone https://github.com/MZahidI/claude-code-notifier.git
cd claude-code-notifier
powershell -ExecutionPolicy Bypass -File scripts\install.ps1
```

Reload VS Code after each change. Send a sample toast without Claude:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\notify.ps1 -Test
```

Run the test suite before you commit (it uses a dry-run mode, so no real toasts appear):

```powershell
powershell -ExecutionPolicy Bypass -File tests\run-tests.ps1
```

It also runs on PowerShell 7, including macOS or Linux (`pwsh -File tests/run-tests.ps1`). `scripts/notify.ps1` is kept ASCII-only and Windows PowerShell 5.1 compatible on purpose: the Windows toast API is not available in PowerShell 7.

The panel is a TypeScript hooks module in `panel/hooks/register.tsx`. Claude Code writes its API types into `panel/.claude-plugin/types/` (git-ignored) the first time it loads the panel from this folder, for example with `claude --plugin-dir panel`; until then the editor cannot resolve `claude-code` imports. Check and test it with the Claude Code CLI:

```
claude plugin validate panel
claude plugin test panel
```

To release a version, raise `version` in `.claude-plugin/plugin.json` (or `panel/.claude-plugin/plugin.json` for the panel) and add a section to `CHANGELOG.md`; users with `autoUpdate` get it on their next start.

## Ideas for later

- Microsoft Teams, Slack or Google Chat message when a task finishes
- Reminder when an approval is still unanswered after a few minutes
- Daily summary toast at a set time
- macOS (Notification Center) and Linux (`notify-send`) support

## License

MIT, see [LICENSE](LICENSE).
