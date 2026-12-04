---
description: Summarise the tasks Claude completed recently (default today, or pass a number of days)
argument-hint: "[days]"
allowed-tools: Bash(powershell.exe:*), Bash(powershell:*)
---

Run this command once. Use `$ARGUMENTS` as the number of days if it is a whole number, otherwise use 1:

```
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/scripts/notify.ps1" -History -Days <days> -DataDir "${CLAUDE_PLUGIN_DATA}"
```

Summarise the output for the user in a few sentences: how many tasks finished, how much time Claude spent working, which projects took the most time, and any errors. Mention the two or three longest tasks by their chat name. Keep it short and do not change any files.
