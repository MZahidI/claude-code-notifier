// What the pane keeps in $.state while a session runs.
/** History range in days: 1 = today, 7 = the last 7 days. */
export type HistoryRange = number

declare module 'claude-code' {
  interface PluginState {
    'task-notifier-panel': {
      /** History range: 1 = today, 7 = the last 7 days. */
      days: Shaped<number>
      /** Bumped after a settings change, so the pane redraws with the new values. */
      tick: Shaped<number>
      /** A refused settings change, shown until the next change. */
      notice: Shaped<string>
    }
  }
}
