import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { Offered, RowTexts } from '../types'

/** What the app writes into its watched-folders mirror: the folders it watches and, since app 0.1.15, the extensions it opens. */
export type Mirror = { opens?: string[]; folders: string[] }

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
/** Of those, at most this many are pages; a newer page pushes the oldest page out, never a file. */
export const MAX_PAGES = 3

/** Maximum characters of a label in the row; a longer one is cut with an ellipsis. */
export const MAX_LABEL = 40

// Change the tag when an entry's fields change: it declines what an earlier version stored
// (0.1.0 kept bare paths, 0.3.x entries had no `url` form), which a resume would otherwise bring back.
const files = atom({ plugin: 'context-raven', key: 'files' } as const, [] as Offered[], { shape: 'offered-3' })
// The row's own texts the agent gave with its last offer, in the language it speaks with the user.
const spoken = atom({ plugin: 'context-raven', key: 'spoken' } as const, {} as RowTexts)
const OFFER_DESCRIPTION = [
  'Offers files and local web pages the user should look at in a row above the prompt; one click opens a file in Context Raven (the formats it shows) or its default app, and a page in the default browser.',
  'Use it right after you create or change a file the user needs to see to decide or review: a mock, a report, a draft, a file he asked you to make. Do not open such a file yourself, and do not offer source code you only edited along the way.',
  `When you have started a local development server, or want to show a page it serves, offer the page instead of opening a browser yourself: give \`url\` in place of \`path\`, an http or https address on localhost, 127.0.0.1, [::1], *.localhost or *.test (for example http://localhost:5173/settings). Any other address is refused. Offer only the page you want the user to look at now: one call takes at most ${MAX_PAGES} pages, and the row keeps the newest ${MAX_PAGES} pages (a newer one pushes the oldest page out). The row holds at most ${MAX_FILES} entries in all, so offer only what the user needs to see.`,
  'Give each file an absolute path (or each page a url) and a label: what the file is, in 1 to 4 words, never the file name. Give two entries different labels. Write the labels, `heading` and `hide` in the language you use with the user (English: "Mock", "Updated specification", heading "View:", hide "Hide"; Slovak: "Mock", "Upravená špecifikácia", heading "Skontroluj:", hide "Skryť"). Offering a file or page already in the row replaces its label and moves it to the end. Then mention the file by path in your reply as usual.',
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
          path: { type: 'string', description: 'Absolute path of an existing file; give this or url' },
          url: { type: 'string', description: 'Address of a page on a local development server (http or https on localhost, 127.0.0.1, [::1], *.localhost or *.test); give this or path' },
          label: { type: 'string', description: 'What the file or page is, 1 to 4 words (e.g. "Mock", "Updated specification", "Dev server"); shown on its button instead of the file name' },
        },
        required: ['label'],
      },
    },
    heading: { type: 'string', description: 'The row\'s heading in the user\'s language, e.g. "View:" or "Skontroluj:"' },
    hide: { type: 'string', description: 'The text of the button that clears the row, in the user\'s language, e.g. "Hide" or "Skryť"' },
  },
  required: ['files'],
}

const GUIDANCE = `## Files to review

When you create or change a file the user should look at to decide or review (a mock, a report, a draft, a file he asked for), offer it with ${OFFER_TOOL}, labelled with what it is in 1 to 4 words: it appears in a row above the prompt and his click opens it. Do not open it for him yourself. When you started a local dev server, or want to show a page it serves, offer its local URL the same way (\`url\` instead of \`path\`) instead of opening a browser yourself. Write labels in the user's language. For English, omit heading and hide to use View: and Hide; otherwise give those texts in the user's language. Give different heading or hide text in the offer when requested.`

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

/** What the plugin offers to open: a file's path or a local page's address. */
const target = (one: Offered) => ('url' in one ? one.url : one.path)

/**
 * Hosts a page may be offered from: this machine's loopback addresses and the names reserved for local
 * development. `*.localhost` and `*.test` are names, not places: they go wherever the hosts file or DNS
 * points them. The address is parsed and its host compared, never matched as text, so `http://localhost@example.com`
 * (host: example.com) and `http://localhost.example.com` are refused.
 */
const isLocalHost = (host: string) => host === 'localhost' || host === '127.0.0.1' || host === '[::1]' || host.endsWith('.localhost') || host.endsWith('.test')

/** The address to open (the parsed form, so what was checked is what is opened), or why it is refused. */
export const parseLocalUrl = (raw: unknown): { url: string; host: string } | { error: string } => {
  const refuse = { error: `Nothing was offered: "${String(raw)}" is not a local development address. A url must be http or https on localhost, 127.0.0.1, [::1], *.localhost or *.test.` }
  if (typeof raw !== 'string') return refuse
  let parsed: URL
  try {
    parsed = new URL(raw.trim())
  } catch {
    return refuse
  }
  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return refuse
  if (!isLocalHost(parsed.hostname)) return refuse

  return { url: parsed.href, host: parsed.host }
}

/**
 * Reads the tool input into entries, or says what is wrong; existence is checked apart. A bare
 * string is still taken as a path (labelled by its file name), so a call shaped for 0.1.0 works.
 */
export const parseOffer = (raw: unknown): { offered: Offered[] } | { error: string } => {
  const list = typeof raw === 'object' && raw !== null ? (raw as { files?: unknown }).files : undefined
  if (!Array.isArray(list) || list.length === 0) return { error: '`files` must be a non-empty array of { path, label } or { url, label }.' }
  const offered: Offered[] = []
  for (const one of list) {
    const entry = (typeof one === 'object' && one !== null ? one : { path: one }) as { path?: unknown; url?: unknown; label?: unknown }
    const given = typeof entry.label === 'string' ? entry.label.replace(/\s+/g, ' ').trim() : ''
    let next: Offered
    if (entry.url !== undefined) {
      if (entry.path !== undefined) return { error: 'Nothing was offered: give a path or a url in one entry, not both.' }
      const local = parseLocalUrl(entry.url)
      if ('error' in local) return local
      next = { url: local.url, label: cut(given || local.host) }
    } else {
      const path = typeof entry.path === 'string' ? entry.path : ''
      if (!/^(?:\/|[A-Za-z]:[\\/]|\\\\[^\\]+\\[^\\]+)/.test(path)) return { error: `Nothing was offered: "${String(entry.path)}" is not an absolute path.` }
      next = { path, label: cut(given || baseName(path)) }
    }
    const at = offered.findIndex(other => target(other) === target(next))
    if (at === -1) offered.push(next)
    else offered[at] = next
  }
  if (offered.filter(one => 'url' in one).length > MAX_PAGES) {
    return { error: `Nothing was offered: at most ${MAX_PAGES} pages fit in the row. Offer only the page the user should look at now.` }
  }

  return { offered }
}

/**
 * Adds offered entries at the end (an offered one moves there, with its new label; a page is the
 * same page by its parsed address). Keeps the newest MAX_PAGES pages, then the newest MAX_FILES entries.
 */
export const addOffered = (list: Offered[], offered: Offered[]) => {
  const added = [...list.filter(one => !offered.some(other => target(other) === target(one))), ...offered]
  let extra = added.filter(one => 'url' in one).length - MAX_PAGES

  return added.filter(one => !('url' in one) || extra-- <= 0).slice(-MAX_FILES)
}

/** The last segment of a POSIX or Windows path. */
const baseName = (path: string) => path.slice(Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\')) + 1)

/** Button labels: each entry's label, numbered where the agent gave two the same one. */
export const labelsFor = (list: Offered[]) =>
  list.map((one, at) => {
    const same = list.filter(other => other.label === one.label)
    if (same.length < 2) return one.label

    return `${one.label} ${list.slice(0, at + 1).filter(other => other.label === one.label).length}`
  })

const isDocument = (path: string) => /\.(md|markdown|html?)$/i.test(path)
const extensionOf = (path: string) => /\.([^./\\]+)$/.exec(baseName(path))?.[1]?.toLowerCase()

/** The system's own opener: the default app for a file, the default browser for an address. */
const systemOpen = (platform: string, argument: string) =>
  platform === 'macos' ? ['open', argument] : platform === 'windows' ? ['rundll32.exe', 'url.dll,FileProtocolHandler', argument] : ['xdg-open', argument]

/**
 * Arguments are passed separately to the OS, including the file path. `viaRaven` says Context
 * Raven should open the file, by `real`, its canonical path; the system opener gets `path`, as
 * offered. By default only Markdown and HTML documents go to Context Raven, which opens them
 * wherever they lie (see `opensInRaven` for the rest).
 */
export const openCommands = (path: string, platform: string, root: string, viaRaven = isDocument(path), real = path): { preferred: string[]; fallback?: string[] } => {
  const fallback = systemOpen(platform, path)
  if (!viaRaven) return { preferred: fallback }
  // Context Raven is handed the path the decision was made on, where the file really is.
  if (platform === 'macos') return { preferred: ['open', '-a', RAVEN_APP, real], fallback }
  if (platform === 'windows') return { preferred: ['powershell.exe', '-NoProfile', '-File', `${root}/skills/context-raven/scripts/open.ps1`, real], fallback }
  return { preferred: ['sh', `${root}/skills/context-raven/scripts/open.sh`, real], fallback }
}

/** The address as its own argument; the system hands it to the default browser. */
export const urlCommand = (url: string, platform: string): string[] => systemOpen(platform, url)

const APP_ID = 'com.contextraven.desktop'
const MIRROR_FILE = 'watched-folders.json'

/**
 * Where the app writes its list of watched folders, as `status.sh` and `status.ps1` spell it
 * CONTEXT_RAVEN_MIRROR is honoured on every platform, as `status.sh` does; the tests use it. Without
 * it there is no app, so no list, on Linux.
 */
export const mirrorLocation = (platform: string, env: { override?: string; home?: string; appData?: string }): string | undefined => {
  if (env.override) return env.override
  if (platform === 'macos' && env.home) return `${env.home}/Library/Application Support/${APP_ID}/${MIRROR_FILE}`
  if (platform === 'windows' && env.appData) return `${env.appData}\\${APP_ID}\\${MIRROR_FILE}`

  return undefined
}

/** Reads the mirror's bytes, or undefined where they are not a whole version-1 mirror (as `status.ps1` insists). A missing or malformed `opens` leaves it out, so the older app's routing holds. */
export const parseMirror = (text: string): Mirror | undefined => {
  let json: unknown
  try {
    json = JSON.parse(text)
  } catch {
    return undefined
  }
  const mirror = json as { version?: unknown; folders?: unknown; opens?: unknown }
  if (typeof json !== 'object' || json === null || mirror.version !== 1 || !Array.isArray(mirror.folders)) return undefined
  const folders: string[] = []
  for (const folder of mirror.folders) {
    const path = (folder as { path?: unknown } | null)?.path
    if (typeof path !== 'string' || path === '') return undefined
    folders.push(path)
  }
  if (!Array.isArray(mirror.opens)) return { folders }

  return { folders, opens: mirror.opens.filter((one): one is string => typeof one === 'string').map(one => one.toLowerCase()) }
}

/** A canonical path as the app spells it: on Windows without the long-path prefix (`\\?\UNC\srv\share` is `\\srv\share`, `\\?\C:\` is `C:\`). */
export const plainPath = (path: string, platform: string) =>
  platform === 'windows' ? path.replace(/^\\\\\?\\UNC\\/i, '\\\\').replace(/^\\\\\?\\(?=[A-Za-z]:\\)/, '') : path

/** A path as comparable text: Windows paths ignore case and the direction of the slash. */
const comparable = (path: string, platform: string) => {
  const text = platform === 'windows' ? plainPath(path, platform).replace(/\\/g, '/').toLowerCase() : path

  return text.length > 1 ? text.replace(/\/+$/, '') : text
}

/** True where `path` lies inside one of the watched folders; a folder itself is not a file inside it. Both are canonical paths (the app writes them so). */
export const inWatchedFolder = (path: string, folders: string[], platform: string) => {
  const file = comparable(path, platform)

  return folders.some(folder => file.startsWith(`${comparable(folder, platform).replace(/\/$/, '')}/`))
}

/**
 * Whether Context Raven should open `path`. Its Markdown and HTML documents, always: the app opens
 * those wherever they lie. Any other file only when the app says it opens that extension
 * (`opens`, which an older app does not write) and the file lies inside a folder it watches; the
 * app shows media only there. No mirror, or one without `opens`, keeps the default app.
 */
export const opensInRaven = (path: string, platform: string, mirror: Mirror | undefined) => {
  if (isDocument(path)) return true
  const extension = extensionOf(path)
  if (!mirror?.opens || !extension || !mirror.opens.includes(extension)) return false

  return inWatchedFolder(path, mirror.folders, platform)
}

/** The mirror as the app last wrote it, or undefined where it cannot be read: the file is missing, or the environment will not say where it is. */
const readMirror = async ($: EngineInterface, platform: string): Promise<Mirror | undefined> => {
  try {
    const location = mirrorLocation(platform, {
      override: await $.env.get('CONTEXT_RAVEN_MIRROR'),
      home: await $.env.get('HOME'),
      appData: await $.env.get('APPDATA'),
    })

    return location ? parseMirror(await $.fs.read(location)) : undefined
  } catch {
    return undefined
  }
}

/** Who opens the file: a document goes to Context Raven without reading anything; another file only by what the app's mirror says. `real` is the canonical path, and the one judged. */
const routeToRaven = async ($: EngineInterface, real: string, platform: string) => {
  if (isDocument(real)) return true
  if (platform !== 'macos' && platform !== 'windows') return false

  return opensInRaven(real, platform, await readMirror($, platform))
}

const openFile = async ($: EngineInterface, path: string) => {
  await update($, files, list => list.filter(one => target(one) !== path), { lasts: 'transcript' })
  try {
    // Resolved once: what the routing judges is what Context Raven is handed.
    const stat = await $.fs.stat(path, { resolve: true }).catch(() => undefined)
    if (!stat) {
      $.ui.toast(`File no longer exists: ${path}`)
      return
    }
    const platform = (await $.session.info()).platform ?? 'unknown'
    const real = plainPath(stat.realPath ?? path, platform)
    const commands = openCommands(path, platform, $.plugin.root, await routeToRaven($, real, platform), real)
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

const openUrl = async ($: EngineInterface, url: string) => {
  await update($, files, list => list.filter(one => target(one) !== url), { lasts: 'transcript' })
  try {
    const run = await $.process.run(urlCommand(url, (await $.session.info()).platform ?? 'unknown'))
    if (run.exitCode !== 0) $.ui.toast(`Could not open ${url}: ${run.stderr.trim() || `exit ${run.exitCode}`}`)
  } catch (error) {
    $.ui.toast(`Could not open ${url}: ${error instanceof Error ? error.message : String(error)}`)
  }
}

const serveOffer = async ($: EngineInterface, input: unknown) => {
  const parsed = parseOffer(input)
  if ('error' in parsed) return { deny: parsed.error }
  const missing: string[] = []
  // A directory exists too, but the row promises a file to open, so only a regular file counts.
  for (const one of parsed.offered) {
    if ('url' in one) continue
    const { path } = one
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
        {list.map((one, at) => {
          const where = target(one)

          return 'url' in one ? (
            <Button key={`url:${where}`} onPress={() => openUrl($, where)}>
              {labels[at] as string}
            </Button>
          ) : (
            <Button key={`file:${where}`} onPress={() => openFile($, where)}>
              {labels[at] as string}
            </Button>
          )
        })}
        <Button key="hide" plain onPress={() => update($, files, () => [], { lasts: 'transcript' })}>
          <Text dimColor>{texts.hide}</Text>
        </Button>
      </Box>
    )
  })
}
