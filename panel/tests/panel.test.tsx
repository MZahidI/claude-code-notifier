import { expect, mock, test } from 'claude-code/testing'
import type { On } from 'claude-code'

const PANE = {
  plugin: 'task-notifier-panel',
  component: 'Pane',
  requestId: 'task-notifier',
  props: {
    title: 'Task Notifier',
    isFocused: false,
    bodyColumns: 60,
    placement: 'dock',
    scroll: { offset: 0, bodyRows: 40 },
    view: {},
  },
} as const

const SURFACES = ['terminal', 'desktop', 'vscode', 'mobile'] as const

const now = Date.now()
const HISTORY = [
  { time: new Date(now - 60_000).toISOString(), event: 'complete', project: 'web', chat: 'Fix login', duration_s: 125 },
  { time: new Date(now - 30_000).toISOString(), event: 'complete', project: 'api', chat: 'Add cache', duration_s: 40 },
  { time: new Date(now - 20_000).toISOString(), event: 'error', project: 'api', chat: '', duration_s: -1 },
  { time: new Date(now - 3 * 86_400_000).toISOString(), event: 'complete', project: 'old', chat: '', duration_s: 999 },
  { time: new Date(now - 30 * 86_400_000).toISOString(), event: 'complete', project: 'ancient', chat: '', duration_s: 5000 },
]
  .map(e => JSON.stringify(e))
  .join('\n')

const ROWS = [
  { key: 'task-notifier.wait_for_agents', label: 'Only notify when all agents are done', kind: 'boolean', value: false, provider: { plugin: 'task-notifier', tier: 'user' }, isLocked: false },
  { key: 'task-notifier.sound', label: 'Notification sound', kind: 'choice', value: 'Default', options: ['Default', 'IM', 'Silent'], provider: { plugin: 'task-notifier', tier: 'user' }, isLocked: false },
  { key: 'task-notifier.min_seconds', label: 'Minimum task duration (seconds)', kind: 'number', value: 20, provider: { plugin: 'task-notifier', tier: 'user' }, isLocked: false },
  { key: 'task-notifier.phone_push', label: 'Phone push', kind: 'text', value: 'secret-topic', provider: { plugin: 'task-notifier', tier: 'user' }, isLocked: false },
  { key: 'theme', label: 'Theme', kind: 'choice', value: 'dark', options: ['dark'], provider: { plugin: 'engine', tier: 'core' }, isLocked: false },
]

// The hooks here stand for the engine: the user's home, the notifier's data folder, its settings.
function engine(on: On, sets: { key: string; value: unknown }[]) {
  mock.env(on, { USERPROFILE: 'C:/Users/me' })
  on('fs.list', () => ({
    value: [{ name: 'task-notifier-claude-code-notifier', kind: 'dir', size: 0, mtimeMs: 0, isLink: false }],
  }) as never)
  on('fs.stat', () => ({ value: { kind: 'file', size: HISTORY.length, mtimeMs: now } }) as never)
  // The engine hands paths over in the OS's own form (backslashes on Windows).
  on('fs.read', (_, e) => ({
    value: e.path.replace(/\\/g, '/').endsWith('task-notifier-claude-code-notifier/history.jsonl') ? HISTORY : '',
  }))
  on('config.list', () => ({ value: ROWS }) as never)
  on('config.set', (_, e) => {
    sets.push({ key: e.key, value: e.value })
    return { value: e.value }
  })
}

test('the pane shows today\'s history on every surface', async ($, on) => {
  engine(on, [])
  for (const surface of SURFACES) {
    const ui = await $.ui.mount({ ...PANE, surface })
    expect((await ui.find({ type: 'Text', text: /done ·/ }))?.text).toBe(
      '2 done · 1 errors · 2m 45s of Claude working time',
    )
    expect(await ui.find({ type: 'Text', text: /web: 1 task/ })).toBeDefined()
    // The 3-day-old task is outside "Today".
    expect(await ui.find({ type: 'Text', text: /old/ })).toBeUndefined()
    await ui.unmount()
  }
})

test('7 days includes older tasks', async ($, on) => {
  engine(on, [])
  const ui = await $.ui.mount({ ...PANE, surface: 'vscode' })
  await ui.press({ key: 'range-week' })
  // Adds the 3-day-old task (999s), not the 30-day-old one.
  expect((await ui.find({ type: 'Text', text: /done ·/ }))?.text).toBe(
    '3 done · 1 errors · 19m 24s of Claude working time',
  )
  expect(await ui.find({ type: 'Text', text: /ancient/ })).toBeUndefined()
  await ui.unmount()
})

test('settings change through the panel on every surface', async ($, on) => {
  const sets: { key: string; value: unknown }[] = []
  engine(on, sets)
  for (const surface of SURFACES) {
    const ui = await $.ui.mount({ ...PANE, surface })
    await ui.press({ key: 'task-notifier.wait_for_agents' })
    await ui.press({ key: 'task-notifier.sound' })
    await ui.press({ key: 'task-notifier.min_seconds:up' })
    await ui.unmount()
  }
  expect(sets.slice(0, 3)).toEqual([
    { key: 'task-notifier.wait_for_agents', value: true },
    { key: 'task-notifier.sound', value: 'IM' },
    { key: 'task-notifier.min_seconds', value: 30 },
  ])
  expect(sets.length).toBe(12)
})

test('only the notifier\'s settings are shown, and a private text is not', async ($, on) => {
  engine(on, [])
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await ui.find({ type: 'Text', text: /Theme/ })).toBeUndefined()
  expect(await ui.find({ type: 'Text', text: /secret-topic/ })).toBeUndefined()
  expect(await ui.find({ type: 'Text', text: /Phone push: set/ })).toBeDefined()
  await ui.unmount()
})

test('the open pane picks up a task that finishes later', async ($, on) => {
  const clock = mock.clock(on)
  let history = HISTORY
  mock.env(on, { USERPROFILE: 'C:/Users/me' })
  on('command.register', () => ({ value: { command: 'notifier' } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('fs.list', () => ({
    value: [{ name: 'task-notifier-claude-code-notifier', kind: 'dir', size: 0, mtimeMs: 0, isLink: false }],
  }) as never)
  on('fs.stat', () => ({ value: { kind: 'file', size: history.length, mtimeMs: now } }) as never)
  on('fs.read', () => ({ value: history }))
  on('config.list', () => ({ value: [] }))

  await $.session.start({ cwd: '/', surface: 'vscode', isInteractive: true })
  const ui = await $.ui.mount({ ...PANE, surface: 'vscode' })
  expect((await ui.find({ type: 'Text', text: /done ·/ }))?.text).toMatch(/^2 done/)

  // The notifier writes one more finished task while the pane stays open.
  history += '\n' + JSON.stringify({ time: new Date(now).toISOString(), event: 'complete', project: 'web', chat: 'New', duration_s: 5 })
  await clock.advance(30_000)
  expect((await ui.find({ type: 'Text', text: /done ·/ }))?.text).toMatch(/^3 done/)
  await ui.unmount()
})

test('without the notifier installed the pane says so', async ($, on) => {
  mock.env(on, {})
  on('config.list', () => ({ value: [] }))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: /No finished tasks/ })).toBeDefined()
  expect(await ui.find({ type: 'Text', text: /not enabled/ })).toBeDefined()
  await ui.unmount()
})
