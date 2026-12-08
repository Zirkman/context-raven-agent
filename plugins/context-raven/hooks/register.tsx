import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { Offered, RowTexts } from '../types'

const PLUGIN = 'context-raven'
const OFFER_TOOL = 'mcp__context-raven__offer'
const OWN_TOOLS = [OFFER_TOOL]
/** What the row says when neither the agent nor the user gave its texts. */
export const DEFAULT_TEXTS: Required<RowTexts> = { heading: 'View:', hide: 'Hide' }
/** Maximum characters of the heading or the hide text. */
export const MAX_ROW_TEXT = 30
const RAVEN_APP = 'Context Raven'
/** At most this many files stay in the row; an older offer gives way to a newer one. */
export const MAX_FILES = 12

/** Maximum characters of a label in the row; a longer one is cut with an ellipsis. */
export const MAX_LABEL = 40

// Change the tag when an entry's fields change: it declines what an earlier version stored
// (0.1.0 kept bare paths), which a resume would otherwise bring back.
const files = atom({ plugin: 'context-raven', key: 'files' } as const, [] as Offered[], { shape: 'offered-2' })
// The row's own texts the agent gave with its last offer, in the language it speaks with the user.
const spoken = atom({ plugin: 'context-raven', key: 'spoken' } as const, {} as RowTexts)
const OFFER_DESCRIPTION = [
  'Offers files the user should look at in a row above the prompt; one click opens a file in Context Raven (Markdown, HTML) or its default app.',
  'Use it right after you create or change a file the user needs to see to decide or review: a mock, a report, a draft, a file he asked you to make. Do not open such a file yourself, and do not offer source code you only edited along the way.',
  'Give each file an absolute path and a label: what the file is, in 1 to 4 words, never the file name. Give two files different labels. Write the labels, `heading` and `hide` in the language you use with the user (English: "Mock", "Updated specification", heading "View:", hide "Hide"; Slovak: "Mock", "Upravená špecifikácia", heading "Skontroluj:", hide "Skryť"). Offering a file already in the row replaces its label and moves it to the end. Then mention the file by path in your reply as usual.',
].join(' ')

const OFFER_SCHEMA = {
  type: 'object',
  properties: {
    files: {
      type: 'array',
      minItems: 1,
      items: {
        type: 'object',
        properties: {
          path: { type: 'string', description: 'Absolute path of an existing file' },
          label: { type: 'string', description: 'What the file is, 1 to 4 words (e.g. "Mock", "Updated specification"); shown on its button instead of the file name' },
        },
        required: ['path', 'label'],
      },
    },
    heading: { type: 'string', description: 'The row\'s heading in the user\'s language, e.g. "View:" or "Skontroluj:"' },
    hide: { type: 'string', description: 'The text of the button that clears the row, in the user\'s language, e.g. "Hide" or "Skryť"' },
  },
  required: ['files'],
}

const GUIDANCE = `## Files to review

When you create or change a file the user should look at to decide or review (a mock, a report, a draft, a file he asked for), offer it with ${OFFER_TOOL}, labelled with what it is in 1 to 4 words: it appears in a row above the prompt and his click opens it. Do not open it for him yourself. Write labels in the user's language. For English, omit heading and hide to use View: and Hide; otherwise give those texts in the user's language. Give different heading or hide text in the offer when requested.`

const oneLine = (value: unknown) => (typeof value === 'string' ? value.replace(/\s+/g, ' ').trim() : '')

/** Reads `heading` and `hide` from a tool input; an empty or missing one is left out, a long one refused. */
export const parseTexts = (raw: unknown): { texts: RowTexts } | { error: string } => {
  const input = (typeof raw === 'object' && raw !== null ? raw : {}) as { heading?: unknown; hide?: unknown }
  const texts: RowTexts = {}
  for (const field of ['heading', 'hide'] as const) {
    const value = oneLine(input[field])
    if (value.length > MAX_ROW_TEXT) return { error: `\`${field}\` is longer than ${MAX_ROW_TEXT} characters.` }
    if (value) texts[field] = value
  }

  return { texts }
}

/** Offered wording takes precedence over the English defaults. */
export const rowTexts = (agent: RowTexts): Required<RowTexts> => ({
  heading: agent.heading ?? DEFAULT_TEXTS.heading,
  hide: agent.hide ?? DEFAULT_TEXTS.hide,
})

const cut = (label: string) => (label.length > MAX_LABEL ? `${label.slice(0, MAX_LABEL - 1).trimEnd()}…` : label)

/**
 * Reads the tool input into entries, or says what is wrong; existence is checked apart. A bare
 * string is still taken as a path (labelled by its file name), so a call shaped for 0.1.0 works.
 */
export const parseOffer = (raw: unknown): { offered: Offered[] } | { error: string } => {
  const list = typeof raw === 'object' && raw !== null ? (raw as { files?: unknown }).files : undefined
  if (!Array.isArray(list) || list.length === 0) return { error: '`files` must be a non-empty array of { path, label }.' }
  const offered: Offered[] = []
  for (const one of list) {
    const entry = (typeof one === 'object' && one !== null ? one : { path: one }) as { path?: unknown; label?: unknown }
    const path = typeof entry.path === 'string' ? entry.path : ''
    if (!/^(?:\/|[A-Za-z]:[\\/]|\\\\[^\\]+\\[^\\]+)/.test(path)) return { error: `Nothing was offered: "${String(entry.path)}" is not an absolute path.` }
    const given = typeof entry.label === 'string' ? entry.label.replace(/\s+/g, ' ').trim() : ''
    const label = cut(given || baseName(path))
    const at = offered.findIndex(other => other.path === path)
    if (at === -1) offered.push({ path, label })
    else offered[at] = { path, label }
  }

  return { offered }
}

/** Adds offered entries at the end (an offered path moves there, with its new label); keeps the newest MAX_FILES. */
export const addOffered = (list: Offered[], offered: Offered[]) =>
  [...list.filter(one => !offered.some(other => other.path === one.path)), ...offered].slice(-MAX_FILES)

/** The last segment of a POSIX or Windows path. */
const baseName = (path: string) => path.slice(Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\')) + 1)

/** Button labels: each entry's label, numbered where the agent gave two the same one. */
export const labelsFor = (list: Offered[]) =>
  list.map((one, at) => {
    const same = list.filter(other => other.label === one.label)
    if (same.length < 2) return one.label

    return `${one.label} ${list.slice(0, at + 1).filter(other => other.label === one.label).length}`
  })

/** Arguments are passed separately to the OS, including the file path. */
export const openCommands = (path: string, platform: string, root: string): { preferred: string[]; fallback?: string[] } => {
  const isDocument = /\.(md|markdown|html?)$/i.test(path)
  const fallback = platform === 'macos' ? ['open', path] : platform === 'windows' ? ['rundll32.exe', 'url.dll,FileProtocolHandler', path] : ['xdg-open', path]
  if (!isDocument) return { preferred: fallback }
  if (platform === 'macos') return { preferred: ['open', '-a', RAVEN_APP, path], fallback }
  if (platform === 'windows') return { preferred: ['powershell.exe', '-NoProfile', '-File', `${root}/skills/context-raven/scripts/open.ps1`, path], fallback }
  return { preferred: ['sh', `${root}/skills/context-raven/scripts/open.sh`, path], fallback }
}

const openFile = async ($: EngineInterface, path: string) => {
  await update($, files, list => list.filter(one => one.path !== path), { lasts: 'transcript' })
  try {
    if (!(await $.fs.exists(path))) {
      $.ui.toast(`File no longer exists: ${path}`)
      return
    }
    const commands = openCommands(path, (await $.session.info()).platform ?? 'unknown', $.plugin.root)
    let run
    try {
      run = await $.process.run(commands.preferred)
    } catch (error) {
      if (!commands.fallback) throw error
      run = await $.process.run(commands.fallback)
      if (run.exitCode !== 0) throw error
      return
    }
    if (run.exitCode !== 0 && commands.fallback) run = await $.process.run(commands.fallback)
    if (run.exitCode !== 0) $.ui.toast(`Could not open ${baseName(path)}: ${run.stderr.trim() || `exit ${run.exitCode}`}`)
  } catch (error) {
    $.ui.toast(`Could not open ${baseName(path)}: ${error instanceof Error ? error.message : String(error)}`)
  }
}

const serveOffer = async ($: EngineInterface, input: unknown) => {
  const parsed = parseOffer(input)
  if ('error' in parsed) return { deny: parsed.error }
  const missing: string[] = []
  // A directory exists too, but the row promises a file to open, so only a regular file counts.
  for (const { path } of parsed.offered) {
    const stat = await $.fs.stat(path, { resolve: true }).catch(() => undefined)
    if (stat?.kind !== 'file') missing.push(path)
  }
  if (missing.length > 0) return { deny: `Nothing was offered: no such file: ${missing.join(', ')}.` }
  const texts = parseTexts(input)
  if ('error' in texts) return { deny: `Nothing was offered: ${texts.error}` }
  await update($, files, list => addOffered(list, parsed.offered), { lasts: 'transcript' })
  if (Object.keys(texts.texts).length > 0) await update($, spoken, old => ({ ...old, ...texts.texts }), { lasts: 'transcript' })
  const list = await read($, files)
  const shown = rowTexts(await read($, spoken))

  return { result: `In the "${shown.heading}" row (${list.length}): ${labelsFor(list).join(', ')}.` }
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await $.tool.register({ name: 'offer', description: OFFER_DESCRIPTION, inputSchema: OFFER_SCHEMA, isDeferred: false })
    return next(e)
  })

  // The guidance joins the system prompt only where a surface draws the row.
  on('prompt.compose', async ($, e, next) => {
    const composed = await next(e)
    if (e.surfaces.length === 0) return composed

    return { sections: [...composed.sections, { id: `${PLUGIN}:guidance`, text: GUIDANCE, scope: 'session' as const }] }
  })

  on('tool.offer', async ($, e, next) => {
    if (OWN_TOOLS.includes(e.tool) && e.agentId !== undefined) return { isOffered: false }

    return next(e)
  }).catch(($, e, next) => (next.called || !OWN_TOOLS.includes(e.tool) ? next(e) : { isOffered: false }))

  on('tool.call', { tool: OFFER_TOOL }, ($, e) => serveOffer($, e)).catch(() => ({
    deny: 'The review row failed to save these files; give the paths in your reply instead.',
  }))

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    if (e.props.hasSurvey) return next(e)
    const list = await read($, files)
    if (list.length === 0) return next(e)
    const labels = labelsFor(list)
    const texts = rowTexts(await read($, spoken))
    const { Box, Button, Text } = $.ui.resolve(e)

    return (
      <Box flexDirection="row" flexWrap="wrap" columnGap={1}>
        <Text bold>{texts.heading}</Text>
        {list.map(({ path }, at) => (
          <Button key={`file:${path}`} onPress={() => openFile($, path)}>
            {labels[at] as string}
          </Button>
        ))}
        <Button key="hide" plain onPress={() => update($, files, () => [], { lasts: 'transcript' })}>
          <Text dimColor>{texts.hide}</Text>
        </Button>
      </Box>
    )
  })
}
