// Task Notifier panel: /notifier opens a pane with the task history that the
// task-notifier plugin writes (history.jsonl) and that plugin's settings.
// Works on every surface Claude Code draws a pane on: CLI, VS Code, desktop.
import { atom, read, update } from 'claude-code'
import type { Register } from 'claude-code'

const PANE = 'task-notifier'
// Settings rows of the notifier plugin are keyed "<plugin>.<option>".
const SETTINGS_PREFIX = 'task-notifier.'
const STEP = 10 // seconds per press for number options (min_seconds)
const REFRESH_MS = 30_000 // re-read the history while the pane is open (a closed pane does not draw)

// Plugin and key spelled as literals: the engine reads them off the source.
const days = atom({ plugin: 'task-notifier-panel', key: 'days' } as const, 1, { shape: 'days-1' })
const tick = atom({ plugin: 'task-notifier-panel', key: 'tick' } as const, 0, { shape: 'tick-1' })
const notice = atom({ plugin: 'task-notifier-panel', key: 'notice' } as const, '', { shape: 'notice-1' })

type Task = { when: Date; event: string; project: string; chat: string; seconds: number }

function formatDuration(seconds: number): string {
  if (seconds < 0) return ''
  const s = Math.round(seconds)
  const h = Math.floor(s / 3600)
  const m = Math.floor((s % 3600) / 60)
  if (h > 0) return `${h}h ${m}m`
  if (m > 0) return `${m}m ${s % 60}s`
  return `${s}s`
}

// Same range as `notify.ps1 -History -Days n`: from local midnight n-1 days ago.
function summarize(text: string, lastDays: number, now: Date) {
  const since = new Date(now)
  since.setHours(0, 0, 0, 0)
  since.setDate(since.getDate() - (lastDays - 1))
  const tasks: Task[] = []
  for (const line of text.split('\n')) {
    if (!line.trim()) continue
    try {
      const e = JSON.parse(line)
      const when = new Date(String(e.time))
      if (!(when >= since)) continue // also drops an unreadable time
      tasks.push({
        when,
        event: String(e.event ?? ''),
        project: String(e.project ?? ''),
        chat: String(e.chat ?? ''),
        seconds: Number(e.duration_s ?? -1),
      })
    } catch {
      // a half-written or broken line: skip it, as the PowerShell history does
    }
  }
  const done = tasks.filter(t => t.event === 'complete')
  const errors = tasks.filter(t => t.event === 'error').length
  const byProject = new Map<string, { count: number; seconds: number }>()
  let total = 0
  for (const t of done) {
    const add = t.seconds > 0 ? t.seconds : 0
    total += add
    const p = byProject.get(t.project) ?? { count: 0, seconds: 0 }
    byProject.set(t.project, { count: p.count + 1, seconds: p.seconds + add })
  }
  const projects = [...byProject.entries()].sort((a, b) => b[1].seconds - a[1].seconds)
  return { done: done.length, errors, total, projects, latest: done.slice(-8).reverse() }
}

function pad(n: number) {
  return String(n).padStart(2, '0')
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await $.command.register({
      name: 'notifier',
      description: 'Open the Task Notifier pane: task history and settings',
    })
    // Tasks finished in any chat land in history.jsonl; redraw so the open pane shows them.
    $.clock.every(REFRESH_MS, () => void update($, tick, t => t + 1))
    return next(e)
  })

  on('command.run', { command: 'notifier' }, async $ => {
    await $.ui.open({ id: PANE, title: 'Task Notifier' })
    return { text: 'Task Notifier pane opened.' }
  })

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const { Box, Text, Button } = $.ui.resolve(e)
    await read($, tick) // redraw after a settings change
    const range = await read($, days)
    const refused = await read($, notice)

    // The notifier's data folder: <config dir>/plugins/data/task-notifier-<marketplace>.
    // Several after a marketplace rename: take the one whose history changed last.
    const home = (await $.env.get('USERPROFILE')) ?? (await $.env.get('HOME'))
    const configDir = (await $.env.get('CLAUDE_CONFIG_DIR')) ?? (home ? `${home}/.claude` : '')
    let history = ''
    if (configDir) {
      const base = `${configDir}/plugins/data`
      const folders = (await $.fs.list(base).catch(() => [])).filter(
        f => f.kind === 'dir' && f.name.startsWith('task-notifier-'),
      )
      let newest = -1
      for (const f of folders) {
        const path = `${base}/${f.name}/history.jsonl`
        const stat = await $.fs.stat(path).catch(() => undefined)
        if (stat && stat.mtimeMs > newest) {
          newest = stat.mtimeMs
          history = String(await $.fs.read(path).catch(() => ''))
        }
      }
    }
    const s = summarize(history, range, new Date())

    const rows = (await $.config.list()).filter(r => r.key.startsWith(SETTINGS_PREFIX))
    const set = async (key: string, value: boolean | string | number) => {
      const result = await $.config.set({ key, value })
      await update($, notice, () => (result.deny ? `Not changed: ${result.deny}` : ''))
      await update($, tick, t => t + 1)
    }
    const stamp = (d: Date) =>
      range > 1
        ? `${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`
        : `${pad(d.getHours())}:${pad(d.getMinutes())}`

    return (
      <Box flexDirection="column">
        <Box flexDirection="row">
          <Text bold>History </Text>
          <Button key="range-today" variant={range === 1 ? 'primary' : 'secondary'} onPress={() => update($, days, () => 1)}>
            Today
          </Button>
          <Text> </Text>
          <Button key="range-week" variant={range === 7 ? 'primary' : 'secondary'} onPress={() => update($, days, () => 7)}>
            7 days
          </Button>
        </Box>
        <Text>
          {s.done} done · {s.errors} errors · {formatDuration(s.total) || '0s'} of Claude working time
        </Text>
        {s.done === 0 && <Text dimColor>No finished tasks in this range yet.</Text>}
        {s.projects.map(([name, p]) => (
          <Text dimColor>
            {'  '}
            {name}: {p.count} task(s), {formatDuration(p.seconds) || '0s'}
          </Text>
        ))}
        {s.latest.map(t => (
          <Text wrap="truncate-end">
            {stamp(t.when)} {formatDuration(t.seconds).padStart(7)} {t.project}
            {t.chat ? ` · ${t.chat}` : ''}
          </Text>
        ))}

        <Text bold> </Text>
        <Text bold>Settings</Text>
        {rows.length === 0 && <Text dimColor>Task Notifier is not enabled, so there is nothing to set.</Text>}
        {refused !== '' && <Text color="red">{refused}</Text>}
        {rows.map(r => {
          if (r.isLocked) {
            return (
              <Text dimColor>
                {r.label}: {String(r.value)} (locked by your organization)
              </Text>
            )
          }
          if (r.kind === 'boolean') {
            return (
              <Button key={r.key} plain onPress={() => set(r.key, !r.value)}>
                {r.value ? '[x] ' : '[ ] '}
                {r.label}
              </Button>
            )
          }
          if (r.kind === 'choice' && r.options && r.options.length > 0) {
            const options = r.options
            const at = options.indexOf(String(r.value))
            const following = options[(at + 1) % options.length] ?? String(r.value)
            return (
              <Button key={r.key} plain onPress={() => set(r.key, following)}>
                {r.label}: {String(r.value)} (change)
              </Button>
            )
          }
          if (r.kind === 'number') {
            const value = Number(r.value) || 0
            return (
              <Box flexDirection="row">
                <Text>
                  {r.label}: {value}{' '}
                </Text>
                <Button key={`${r.key}:down`} onPress={() => set(r.key, Math.max(0, value - STEP))}>
                  -{STEP}
                </Button>
                <Text> </Text>
                <Button key={`${r.key}:up`} onPress={() => set(r.key, value + STEP)}>
                  +{STEP}
                </Button>
              </Box>
            )
          }
          // Text options (phone_push): may hold a private topic, so only say whether it is set.
          return (
            <Text dimColor>
              {r.label}: {r.value ? 'set' : 'not set'} (edit in settings.json)
            </Text>
          )
        })}
      </Box>
    )
  })
}
