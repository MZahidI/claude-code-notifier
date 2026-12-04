# Changelog

## Panel 0.1.0

- New optional plugin `task-notifier-panel` (folder `panel/`): `/notifier` opens a pane with the task history (today or 7 days) and Task Notifier's settings, in the CLI, VS Code and the desktop app
- The open pane refreshes every 30 seconds, so a task that just finished shows up without a click

## 1.1.0

- Install from GitHub (`MZahidI/claude-code-notifier`); the marketplace is renamed from `task-notifier-local` to `claude-code-notifier`, so the plugin id is now `task-notifier@claude-code-notifier`
- `scripts/install.ps1` is now a development tool that loads a working copy
- Fix: `/task-notifier:history` and `/task-notifier:test` used the wrong data folder ("No task history yet") because Claude's shell has no `CLAUDE_PLUGIN_DATA`

- New option `wait_for_agents`: one toast when the prompt and all its background agents are done, timed from your prompt, instead of one per agent report. It waits only for agents that prompt started, so a later prompt still gets its toast while an older agent runs
- Fix: an agent reporting back no longer replaces the stored "last prompt" with `<task-notification>` text

## 1.0.1

- `scripts/install.ps1`: installs without `/plugin`, which the VS Code extension does not offer
- README: VS Code install steps, settings via `pluginConfigs`
- Fix: `-Test` / `/task-notifier:test` no longer adds a fake task to the history
- Fix: duration prefers the transcript, so a lost race with the Prompt hook cannot show a stale, far too long time; slash-command turns count from their own start
- Fix: git submodules and worktrees show their own branch instead of the parent repo's

## 1.0.0

- Windows toast when a prompt completes, per chat, with chat title, reply preview and duration
- "Approval needed" and "Claude has a question" toasts, cleared automatically when the chat finishes
- Error toasts for rate limits, overloads, sign-in and other failures
- Click to bring the project's editor window to the front (VS Code, Insiders, Cursor, Windsurf, VSCodium)
- Options: minimum duration, skip when focused, sound, reply preview, sender, phone push (ntfy), history
- `/task-notifier:test` and `/task-notifier:history` commands
- Transcript fallback for duration and chat label when replies are very fast
