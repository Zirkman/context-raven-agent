export type Offered = { path: string; label: string }
export type RowTexts = { heading?: string; hide?: string }

declare module 'claude-code' {
  interface PluginState {
    'context-raven': {
      files: Shaped<Offered[]>
      spoken: RowTexts
    }
  }
}
