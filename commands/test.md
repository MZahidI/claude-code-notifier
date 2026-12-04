---
description: Send a sample Windows toast to check that Task Notifier works
allowed-tools: Bash(powershell.exe:*), Bash(powershell:*)
---

Send a sample Task Notifier toast by running this command once (Windows only):

```
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/scripts/notify.ps1" -Test -DataDir "${CLAUDE_PLUGIN_DATA}"
```

Then tell the user in one or two sentences what the command printed and that a toast should have appeared in the bottom-right corner of the screen.

If the command failed or reported that no toast was shown, read the last 20 lines of `notifier.log` in the data folder the command printed and briefly suggest the most likely fix from this list: Do Not Disturb or Focus is on; notifications for "Claude Code" are turned off in Settings > System > Notifications; or set the plugin option `sender` to "Windows PowerShell" with /plugin configure.

Do not change any files.
