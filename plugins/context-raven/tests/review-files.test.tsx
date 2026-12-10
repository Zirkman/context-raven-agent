// What these tests guard: a file the agent offered must reach the row, a click must open THAT
// file with the right app and take it out of the row, and nothing the agent did not offer (or
// that does not exist) may appear. They drive the real hooks (offer → band → press).
// Also: a page on a local development server must reach the row only from an address on this
// machine, and open in the browser; and a file other than a document must open in Context Raven
// only where the app's own list of watched folders and openable formats (the mirror) says so.
// Not tested here (checked by hand in a real session): how a live terminal paints the row, and
// that macOS really brings Context Raven up.

import { describe, expect, test } from 'claude-code/testing'
import type { On } from 'claude-code'

import {
  addOffered, inWatchedFolder, labelsFor, MAX_FILES, MAX_LABEL, MAX_ROW_TEXT, mirrorLocation, openCommands, opensInRaven, parseLocalUrl, parseMirror, parseOffer, rowTexts, urlCommand,
} from '../hooks/register'

const OFFER = 'mcp__context-raven__offer'
const BAND = {
  plugin: 'context-raven',
  component: 'AbovePrompt',
  requestId: 'band',
  surface: 'terminal',
  props: { hasSurvey: false, isCollapsed: false, isWorking: false, maxRows: 10, bodyColumns: 80, scroll: { offset: 0, bodyRows: 10 }, view: {} },
} as const
const COMPOSE = { model: 'm', promptModel: 'm', surfaces: ['terminal'], tools: [], outputStyle: null, traits: [] }

const MOCK = '/r/docs/review/2026-12-06-mock.html'
const REPORT = '/r/docs/review/2026-12-06-report.md'
const SHOT = '/r/docs/review/shot.png'

/** What the mirror (`watched-folders.json`) holds in the app that knows `opens`, and in the older one that does not; the shape the app writes. */
const MIRROR_OPENS = '{"version":1,"updatedAt":"2026-12-10T10:00:00.000Z","folders":[{"name":"docs","path":"/r/docs"},{"name":"Shared","path":"/r/shared","addedBy":"link"}],"opens":["html","md","png","mp4"]}'
const MIRROR_OLD = '{"version":1,"updatedAt":"2026-12-10T10:00:00.000Z","folders":[{"name":"docs","path":"/r/docs"},{"name":"Shared","path":"/r/shared","addedBy":"link"}]}'
const MAC_MIRROR = '/Users/ann/Library/Application Support/com.contextraven.desktop/watched-folders.json'

type Setup = {
  /** The text of the mirror at the location the app writes it for this platform (or at CONTEXT_RAVEN_MIRROR); none: the file is absent. */
  mirror?: string
  platform?: string
  env?: Record<string, string>
  /** Where a path leads once links are followed. */
  real?: Record<string, string>
}

/** The engine beneath the plugin: which files exist, every command the plugin ran, every file it read. */
function world(on: On, existing: string[] = [MOCK, REPORT, SHOT], failRaven = false, dirs: string[] = [], setup: Setup = {}) {
  const runs: string[][] = []
  const toasts: string[] = []
  const reads: string[] = []
  const present = new Set(existing)
  // The test engine resolves a path against the host's working directory before a hook sees it, so
  // a Windows path arrives behind that prefix; the fixture takes the prefix off again.
  const plain = (path: string) => path.replace(/^.*?(?=[A-Za-z]:\\)/, '')
  const platform = setup.platform ?? 'macos'
  const env: Record<string, string> = { HOME: '/Users/ann', APPDATA: 'C:\\Users\\ann\\AppData\\Roaming', ...setup.env }
  const mirrorAt = env.CONTEXT_RAVEN_MIRROR ?? (platform === 'windows' ? `${env.APPDATA}\\com.contextraven.desktop\\watched-folders.json` : MAC_MIRROR)
  on('tool.register', ($, e) => ({ value: { name: `mcp__context-raven__${(e as { name: string }).name}` } }) as never)
  on('fs.exists', ($, e) => ({ value: present.has(plain((e as { path: string }).path)) || dirs.includes(plain((e as { path: string }).path)) }) as never)
  on('fs.stat', ($, e) => {
    const path = plain((e as { path: string }).path)
    if (present.has(path)) return { value: { kind: 'file', size: 1, mtimeMs: 0, isLink: false, realPath: setup.real?.[path] ?? path } } as never
    if (dirs.includes(path)) return { value: { kind: 'dir', size: 0, mtimeMs: 0, isLink: false, realPath: path } } as never
    throw new Error(`ENOENT: ${path}`)
  })
  on('fs.read', ($, e) => {
    const path = plain((e as { path: string }).path)
    reads.push(path)
    if (path !== mirrorAt || setup.mirror === undefined) throw new Error(`ENOENT: ${path}`)
    return { value: setup.mirror } as never
  })
  on('env.get', ($, e) => ({ value: env[(e as { name: string }).name] }) as never)
  on('process.run', ($, e) => {
    runs.push([...((e as { argv: string[] }).argv)])
    return { value: { exitCode: failRaven && runs.length === 1 ? 1 : 0, stdout: '', stderr: '' } } as never
  })
  on('ui.toast', ($, e) => {
    toasts.push(String((e as { text?: unknown }).text ?? ''))
    return { value: undefined } as never
  })
  on('session.info', () => ({ value: { platform } }) as never)
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('prompt.compose', () => ({ sections: [{ id: 'core', text: 'core', scope: 'session' }] }) as never)
  on('tool.offer', () => ({ isOffered: true }) as never)
  return { runs, toasts, present, reads }
}

const start = ($: any) => $.session.start({ cwd: '/r', surface: 'terminal', isInteractive: true })
const offer = ($: any, files: unknown) => $.tool.call({ tool: OFFER, files })
const item = (path: string, label: string) => ({ path, label })
const M = item(MOCK, 'Mock')
const R = item(REPORT, 'Updated specification')
const S = item(SHOT, 'Screenshot')
const refused = (r: any) => r?.isError === true || typeof r?.deny === 'string'
const band = ($: any) => $.ui.mount(BAND)

describe('offering', () => {
  test('offered files show in the row under "View:", each button named by its label, not its file name', async ($, on) => {
    world(on)
    await start($)
    const r = await offer($, [M, R])
    expect(refused(r)).toBe(false)
    const ui = await band($)
    expect(await ui.find({ type: 'Text', text: /^View:$/ })).toBeDefined()
    expect((await ui.find({ key: `file:${MOCK}` }))?.text).toBe('Mock')
    expect((await ui.find({ key: `file:${REPORT}` }))?.text).toBe('Updated specification')
  })

  test('re-offering a file replaces its label', async ($, on) => {
    world(on)
    await start($)
    await offer($, [M])
    await offer($, [item(MOCK, 'Mock v2')])
    expect((await (await band($)).find({ key: `file:${MOCK}` }))?.text).toBe('Mock v2')
  })

  test('nothing offered: no row at all', async ($, on) => {
    world(on)
    await start($)
    const ui = await band($)
    expect(await ui.find({ key: 'hide' })).toBeUndefined()
  })

  test('a missing file or a relative path refuses the whole call, and nothing is offered', async ($, on) => {
    world(on)
    await start($)
    expect(refused(await offer($, [M, item('/r/gone.md', 'Gone')]))).toBe(true)
    expect(refused(await offer($, [item('docs/review/x.md', 'Relative')]))).toBe(true)
    const ui = await band($)
    expect(await ui.find({ key: `file:${MOCK}` })).toBeUndefined()
  })

  test('a directory is not a file: offering one refuses the call, and nothing is offered', async ($, on) => {
    // MUTATION: back to `$.fs.exists(path)` in serveOffer → the directory is offered, `refused` false.
    world(on, [MOCK], false, ['/r/docs/review'])
    await start($)
    expect(refused(await offer($, [M, item('/r/docs/review', 'Folder')]))).toBe(true)
    const ui = await band($)
    expect(await ui.find({ key: `file:${MOCK}` })).toBeUndefined()
  })

  test('a subagent is not offered the tool; the main session is', async ($, on) => {
    world(on)
    await start($)
    const asked = async (extra: Record<string, unknown>) =>
      ((await $.tool.offer({ tool: OFFER, provider: { plugin: 'context-raven', tier: 'user' }, for: 'list', ...extra })) as { isOffered: boolean }).isOffered
    expect(await asked({})).toBe(true)
    expect(await asked({ agentId: 'a1' })).toBe(false)
  })

  test('the guidance joins a session that draws somewhere, not one with no surface', async ($, on) => {
    world(on)
    await start($)
    const section = async (surfaces: any[]) =>
      ((await $.prompt.compose({ ...COMPOSE, surfaces } as any)) as unknown as { sections: { id: string; text: string }[] }).sections.find(one => one.id === 'context-raven:guidance')
    expect((await section(['terminal']))?.text).toContain(OFFER)
    expect(await section([])).toBeUndefined()
  })
})

const heading = async (ui: any) => (await ui.find({ type: 'Text', text: /:$/ }))?.text
const hideText = async (ui: any) => (await ui.find({ key: 'hide' }))?.text

describe('the row speaks the user\'s language', () => {
  test('with no texts given the row is in English', async ($, on) => {
    world(on)
    await start($)
    await offer($, [M])
    const ui = await band($)
    expect(await heading(ui)).toBe('View:')
    expect(await hideText(ui)).toBe('Hide')
  })

  test('the agent\'s heading and hide text show, and stay for a later offer that gives none', async ($, on) => {
    world(on)
    await start($)
    expect(refused(await $.tool.call({ tool: OFFER, files: [M], heading: 'Skontroluj:', hide: 'Skryť' }))).toBe(false)
    await offer($, [R])
    const ui = await band($)
    expect(await heading(ui)).toBe('Skontroluj:')
    expect(await hideText(ui)).toBe('Skryť')
  })

  test('a heading longer than the limit refuses the offer, and nothing is offered', async ($, on) => {
    world(on)
    await start($)
    expect(refused(await $.tool.call({ tool: OFFER, files: [M], heading: 'x'.repeat(MAX_ROW_TEXT + 1) }))).toBe(true)
    expect(await (await band($)).find({ key: `file:${MOCK}` })).toBeUndefined()
  })


})

describe('clicking', () => {
  test('a Markdown file opens in Context Raven and leaves the row; the other stays', async ($, on) => {
    const w = world(on)
    await start($)
    await offer($, [M, R])
    const ui = await band($)
    await ui.press({ key: `file:${REPORT}` })
    expect(w.runs).toEqual([['open', '-a', 'Context Raven', REPORT]])
    expect(await ui.find({ key: `file:${REPORT}` })).toBeUndefined()
    expect(await ui.find({ key: `file:${MOCK}` })).toBeDefined()
  })

  test('a PNG opens in its default app, not in Context Raven', async ($, on) => {
    const w = world(on)
    await start($)
    await offer($, [S])
    await (await band($)).press({ key: `file:${SHOT}` })
    expect(w.runs).toEqual([['open', SHOT]])
  })

  test('when Context Raven cannot open a document, the default app opens it', async ($, on) => {
    const w = world(on, undefined, true)
    await start($)
    await offer($, [R])
    await (await band($)).press({ key: `file:${REPORT}` })
    expect(w.runs).toEqual([['open', '-a', 'Context Raven', REPORT], ['open', REPORT]])
  })

  test('a file deleted after the offer is not opened; a toast says so', async ($, on) => {
    const w = world(on)
    await start($)
    await offer($, [M])
    w.present.delete(MOCK)
    await (await band($)).press({ key: `file:${MOCK}` })
    expect(w.runs).toEqual([])
    expect(w.toasts.join(' ')).toContain('no longer exists')
  })

  test('Hide clears the row', async ($, on) => {
    world(on)
    await start($)
    await offer($, [M, R])
    const ui = await band($)
    await ui.press({ key: 'hide' })
    expect(await ui.find({ key: 'hide' })).toBeUndefined()
    expect(await ui.find({ key: `file:${MOCK}` })).toBeUndefined()
    expect(await ui.find({ key: `file:${REPORT}` })).toBeUndefined()
  })
})

const DEV = 'http://localhost:5173/settings'
const devButton = (url: string) => ({ key: `url:${url}` })
const MAC_OPEN_RAVEN = (path: string) => ['open', '-a', 'Context Raven', path]
const GIF = '/r/docs/review/anim.gif'
const NEAR = '/r/docs2/review/near.png'
const OUTSIDE = '/elsewhere/pic.png'
const ALL = [MOCK, REPORT, SHOT, GIF, NEAR, OUTSIDE]

describe('a page from a local development server', () => {
  test('an offered local address shows as a button and opens in the browser, the address as its own argument', async ($, on) => {
    const w = world(on)
    await start($)
    expect(refused(await offer($, [{ url: DEV, label: 'Dev server' }]))).toBe(false)
    const ui = await band($)
    expect((await ui.find(devButton(DEV)))?.text).toBe('Dev server')
    await ui.press(devButton(DEV))
    expect(w.runs).toEqual([['open', DEV]])
    expect(await ui.find(devButton(DEV))).toBeUndefined()
  })

  test('on Windows and Linux the address goes to the default browser through the system opener', async ($, on) => {
    // MUTATION: urlCommand sending a URL through the Context Raven opener (`powershell.exe … open.ps1`) → runs differ, red.
    const w = world(on, undefined, false, [], { platform: 'windows' })
    await start($)
    await offer($, [{ url: DEV, label: 'Dev server' }])
    await (await band($)).press(devButton(DEV))
    expect(w.runs).toEqual([['rundll32.exe', 'url.dll,FileProtocolHandler', DEV]])
    expect(urlCommand(DEV, 'linux')).toEqual(['xdg-open', DEV])
  })

  test('it is offered without a file on disk, next to a file, and a re-offer replaces its label', async ($, on) => {
    world(on, [MOCK])
    await start($)
    await offer($, [M, { url: DEV, label: 'Dev server' }])
    await offer($, [{ url: DEV, label: 'Settings page' }])
    const ui = await band($)
    expect((await ui.find(devButton(DEV)))?.text).toBe('Settings page')
    expect((await ui.find({ key: `file:${MOCK}` }))?.text).toBe('Mock')
  })

  test('without a label the button shows the host and port', async ($, on) => {
    world(on)
    await start($)
    await offer($, [{ url: DEV }])
    expect((await (await band($)).find(devButton(DEV)))?.text).toBe('localhost:5173')
  })

  test('an address that is not on this machine refuses the whole call, and nothing is offered', async ($, on) => {
    // MUTATION: drop the `isLocalHost` check in parseLocalUrl → https://example.com is offered, `refused` false.
    world(on)
    await start($)
    for (const url of ['https://example.com', 'file:///etc/passwd', 'http://localhost@example.com', 'http://localhost.example.com', 'javascript:alert(1)']) {
      expect(refused(await offer($, [M, { url, label: 'Page' }]))).toBe(true)
    }
    const ui = await band($)
    expect(await ui.find({ key: `file:${MOCK}` })).toBeUndefined()
    expect(await ui.find({ key: 'hide' })).toBeUndefined()
  })

  test('one entry gives a path or a url, not both', async ($, on) => {
    // MUTATION: drop the both-given check in parseOffer → the entry is offered as a page, `refused` false.
    world(on)
    await start($)
    expect(refused(await offer($, [{ path: MOCK, url: DEV, label: 'Both' }]))).toBe(true)
  })

  test('a browser that cannot start says so in a toast', async ($, on) => {
    const w = world(on, undefined, true)
    await start($)
    await offer($, [{ url: DEV, label: 'Dev server' }])
    await (await band($)).press(devButton(DEV))
    expect(w.toasts.join(' ')).toContain('Could not open http://localhost:5173/settings')
  })

  test('the tool description and the system prompt tell the agent to offer the dev server it started', async ($, on) => {
    // MUTATION: drop the dev-server sentence from GUIDANCE → no "dev server" in the section, red.
    world(on)
    await start($)
    const composed = (await $.prompt.compose({ ...COMPOSE, surfaces: ['terminal'] } as any)) as unknown as { sections: { id: string; text: string }[] }
    const text = composed.sections.find(one => one.id === 'context-raven:guidance')?.text ?? ''
    expect(text).toMatch(/dev server/)
    expect(text).toContain('url')
  })
})

describe('which app opens a file', () => {
  const press = async ($: any, path: string) => {
    await start($)
    await offer($, [item(path, 'Pic')])
    await (await band($)).press({ key: `file:${path}` })
  }

  test('an extension the app opens, inside a watched folder: Context Raven opens it', async ($, on) => {
    // MUTATION: `opensInRaven` answering false for every non-document → the default app opens it, red.
    const w = world(on, ALL, false, [], { mirror: MIRROR_OPENS })
    await press($, SHOT)
    expect(w.runs).toEqual([MAC_OPEN_RAVEN(SHOT)])
    expect(w.reads).toEqual([MAC_MIRROR])
  })

  test('outside every watched folder the default app opens it', async ($, on) => {
    // MUTATION: `inWatchedFolder` answering true → Context Raven is asked to open /elsewhere/pic.png, red.
    const w = world(on, ALL, false, [], { mirror: MIRROR_OPENS })
    await press($, OUTSIDE)
    expect(w.runs).toEqual([['open', OUTSIDE]])
  })

  test('a folder whose name only starts like a watched folder is not inside it', async ($, on) => {
    // MUTATION: compare the folder without its trailing "/" (`/r/docs` prefix) → /r/docs2/… counts as inside, red.
    const w = world(on, ALL, false, [], { mirror: MIRROR_OPENS })
    await press($, NEAR)
    expect(w.runs).toEqual([['open', NEAR]])
  })

  test('an extension the app does not list goes to the default app, even inside a watched folder', async ($, on) => {
    // MUTATION: drop the `opens.includes(extension)` test → anim.gif goes to Context Raven, red.
    const w = world(on, ALL, false, [], { mirror: MIRROR_OPENS })
    await press($, GIF)
    expect(w.runs).toEqual([['open', GIF]])
  })

  test('a mirror without `opens` (an older app) sends a PNG to the default app', async ($, on) => {
    // MUTATION: a missing `opens` read as "everything" → Context Raven opens the PNG, red.
    const w = world(on, ALL, false, [], { mirror: MIRROR_OLD })
    await press($, SHOT)
    expect(w.runs).toEqual([['open', SHOT]])
  })

  const unreadable: [string, string | undefined][] = [
    ['absent', undefined],
    ['cut off', '{"version":1,"folders":['],
    ['another version', '{"version":2,"folders":[{"name":"docs","path":"/r/docs"}],"opens":["png"]}'],
    ['a folder without a path', '{"version":1,"folders":[{"name":"docs","path":"/r/docs"},{"name":"x"}],"opens":["png"]}'],
  ]
  for (const [what, mirror] of unreadable) {
    test(`a mirror that is ${what} keeps the default app for a PNG, and Markdown still opens in Context Raven`, async ($, on) => {
      // MUTATION: parseMirror taking the folders and `opens` without the version / path checks → the second and fourth PNG open in Context Raven, red.
      const w = world(on, ALL, false, [], { mirror })
      await start($)
      await offer($, [item(SHOT, 'Pic'), R])
      const ui = await band($)
      await ui.press({ key: `file:${SHOT}` })
      await ui.press({ key: `file:${REPORT}` })
      expect(w.runs).toEqual([['open', SHOT], MAC_OPEN_RAVEN(REPORT)])
    })
  }

  test('Markdown and HTML open in Context Raven wherever they lie, mirror or not', async ($, on) => {
    // MUTATION: subject documents to the opens + watched-folder test too → the Markdown outside /r/docs goes to the default app, red.
    const OUT_MD = '/elsewhere/notes.md'
    const w = world(on, [...ALL, OUT_MD], false, [], { mirror: MIRROR_OPENS })
    await press($, OUT_MD)
    expect(w.runs).toEqual([MAC_OPEN_RAVEN(OUT_MD)])
    expect(w.reads).toEqual([])
  })

  test('the folder is judged by where the file really is, the file is opened by the path it was offered by', async ($, on) => {
    // MUTATION: judge the offered path instead of `realPath` → /r/link/shot.png is outside every folder, red.
    const LINKED = '/r/link/shot.png'
    const w = world(on, [...ALL, LINKED], false, [], { mirror: MIRROR_OPENS, real: { [LINKED]: SHOT } })
    await press($, LINKED)
    expect(w.runs).toEqual([MAC_OPEN_RAVEN(LINKED)])
  })

  test('when Context Raven cannot open the media file, the default app does', async ($, on) => {
    const w = world(on, ALL, true, [], { mirror: MIRROR_OPENS })
    await press($, SHOT)
    expect(w.runs).toEqual([MAC_OPEN_RAVEN(SHOT), ['open', SHOT]])
  })

  test('CONTEXT_RAVEN_MIRROR names the mirror to read', async ($, on) => {
    // MUTATION: ignore `override` in mirrorLocation → the default location holds no mirror, the PNG goes to the default app, red.
    const w = world(on, ALL, false, [], { mirror: MIRROR_OPENS, env: { CONTEXT_RAVEN_MIRROR: '/tmp/test-mirror.json' } })
    await press($, SHOT)
    expect(w.reads).toEqual(['/tmp/test-mirror.json'])
    expect(w.runs).toEqual([MAC_OPEN_RAVEN(SHOT)])
  })

  test('on Windows the mirror is under %APPDATA%, and paths compare without case or slash direction', async ($, on) => {
    // MUTATION: `comparable` without `.toLowerCase()` → C:\Users\ann\Proj\Shot.PNG is outside c:\users\ann\proj, red.
    const FILE = 'C:\\Users\\ann\\proj\\Shots\\Shot.PNG'
    const OTHER = 'C:\\Users\\ann\\proj2\\x.png'
    const mirror = '{"version":1,"folders":[{"name":"proj","path":"c:\\\\users\\\\ann\\\\PROJ"}],"opens":["png"]}'
    const w = world(on, [FILE, OTHER], false, [], { platform: 'windows', mirror })
    await start($)
    await offer($, [item(FILE, 'Shot'), item(OTHER, 'Other')])
    const ui = await band($)
    await ui.press({ key: `file:${FILE}` })
    await ui.press({ key: `file:${OTHER}` })
    expect(w.reads).toEqual(['C:\\Users\\ann\\AppData\\Roaming\\com.contextraven.desktop\\watched-folders.json', 'C:\\Users\\ann\\AppData\\Roaming\\com.contextraven.desktop\\watched-folders.json'])
    expect(w.runs.map(run => [run[0], run[3]?.endsWith('/skills/context-raven/scripts/open.ps1'), run.at(-1)])).toEqual([
      ['powershell.exe', true, FILE],
      ['rundll32.exe', undefined, OTHER],
    ])
  })

  test('on Linux there is no app, so the mirror is not read and the default app opens the file', async ($, on) => {
    // MUTATION: drop the macOS-or-Windows gate in routeToRaven → the mirror at CONTEXT_RAVEN_MIRROR is read and Context Raven's opener runs, red.
    const w = world(on, ALL, false, [], { platform: 'linux', mirror: MIRROR_OPENS, env: { CONTEXT_RAVEN_MIRROR: '/tmp/test-mirror.json' } })
    await press($, SHOT)
    expect(w.runs).toEqual([['xdg-open', SHOT]])
    expect(w.reads).toEqual([])
  })
})

describe('pure parts', () => {
  test('parseOffer: a repeated path keeps its last label; a relative path or empty list is refused', () => {
    expect(parseOffer({ files: [M, item(MOCK, 'Mock B'), R] })).toEqual({ offered: [item(MOCK, 'Mock B'), R] })
    expect('error' in parseOffer({ files: [item('x.md', 'X')] })).toBe(true)
    expect('error' in parseOffer({ files: [] })).toBe(true)
  })

  test('parseOffer: no label falls back to the file name; a bare string still works; a long label is cut', () => {
    expect(parseOffer({ files: [{ path: MOCK }] })).toEqual({ offered: [item(MOCK, '2026-12-06-mock.html')] })
    expect(parseOffer({ files: [REPORT] })).toEqual({ offered: [item(REPORT, '2026-12-06-report.md')] })
    // MUTATION: baseName splitting on '/' only → the label is the whole Windows path, cut from the start.
    expect(parseOffer({ files: ['C:\\Users\\ann\\review\\plan.md'] })).toEqual({ offered: [item('C:\\Users\\ann\\review\\plan.md', 'plan.md')] })
    const long = 'x'.repeat(MAX_LABEL + 10)
    const got = parseOffer({ files: [item(MOCK, long)] }) as { offered: { label: string }[] }
    expect(got.offered[0]?.label.length).toBe(MAX_LABEL)
    expect(got.offered[0]?.label.endsWith('…')).toBe(true)
  })

  test('a re-offered file moves to the end; the row keeps the newest MAX_FILES', () => {
    expect(addOffered([M, R], [item(MOCK, 'Mock v2')])).toEqual([R, item(MOCK, 'Mock v2')])
    const many = Array.from({ length: MAX_FILES + 3 }, (_, i) => item(`/r/f${i}.md`, `F${i}`))
    const kept = addOffered([], many)
    expect(kept.length).toBe(MAX_FILES)
    expect(kept[kept.length - 1]).toEqual(item(`/r/f${MAX_FILES + 2}.md`, `F${MAX_FILES + 2}`))
  })

  test('two files with the same label are numbered; distinct labels stay as given', () => {
    expect(labelsFor([item('/a', 'Mock'), item('/b', 'Mock'), item('/c', 'Report')])).toEqual(['Mock 1', 'Mock 2', 'Report'])
  })

  test('row texts default and accept offered wording', () => {
    expect(rowTexts({})).toEqual({ heading: 'View:', hide: 'Hide' })
    expect(rowTexts({ heading: 'Pozri:', hide: 'Skryť' })).toEqual({ heading: 'Pozri:', hide: 'Skryť' })
  })

  test('platform commands keep the path as an argument', () => {
    const path = 'C:\\Review files\\test.md'
    expect(openCommands(path, 'windows', '/plugin').preferred.slice(-1)).toEqual([path])
    expect(openCommands(path, 'windows', '/plugin').fallback?.slice(-1)).toEqual([path])
    expect(openCommands('/x.md', 'linux', '/plugin').preferred.slice(-1)).toEqual(['/x.md'])
    expect(openCommands('/x.png', 'linux', '/plugin').preferred).toEqual(['xdg-open', '/x.png'])
  })
})

describe('the address and mirror rules', () => {
  test('parseLocalUrl accepts http and https on the local hosts and returns the parsed address', () => {
    for (const url of ['http://localhost:5173/x', 'https://127.0.0.1:8443', 'http://[::1]:3000/', 'http://app.localhost:4000', 'http://shop.test/cart']) {
      expect('url' in parseLocalUrl(url)).toBe(true)
    }
    // What was checked is what is opened: the parsed form, with the host in lower case.
    expect(parseLocalUrl(' HTTP://LocalHost:5173 ')).toEqual({ url: 'http://localhost:5173/', host: 'localhost:5173' })
  })

  test('parseLocalUrl refuses other schemes, other hosts and hosts that only look local', () => {
    // MUTATION: drop the protocol test → ftp://localhost and file://localhost/… pass (their host is localhost), red.
    // MUTATION: `host.endsWith('localhost')` without the dot → http://notlocalhost passes, red.
    for (const url of [
      'ftp://localhost', 'file://localhost/etc/passwd', 'file:///etc/passwd', 'https://example.com', 'http://notlocalhost', 'http://test', 'http://a.test.example.com',
      'http://127.0.0.1.nip.io', 'http://0.0.0.0', 'http://localhost@example.com', 'http://localhost:80@example.com', 'localhost:3000', '//localhost', '', 'not a url', 42,
    ]) {
      expect('error' in parseLocalUrl(url)).toBe(true)
    }
  })

  test('mirrorLocation: where the app writes it on each system, none where there is no app', () => {
    expect(mirrorLocation('macos', { home: '/Users/ann' })).toBe(MAC_MIRROR)
    expect(mirrorLocation('windows', { appData: 'C:\\Users\\ann\\AppData\\Roaming' })).toBe('C:\\Users\\ann\\AppData\\Roaming\\com.contextraven.desktop\\watched-folders.json')
    expect(mirrorLocation('linux', { home: '/home/ann' })).toBeUndefined()
    expect(mirrorLocation('macos', {})).toBeUndefined()
  })

  test('parseMirror keeps the watched folders and the lower-cased opens; a bad opens or a bad file leaves nothing it cannot trust', () => {
    expect(parseMirror(MIRROR_OPENS)).toEqual({ folders: ['/r/docs', '/r/shared'], opens: ['html', 'md', 'png', 'mp4'] })
    expect(parseMirror(MIRROR_OLD)).toEqual({ folders: ['/r/docs', '/r/shared'] })
    expect(parseMirror('{"version":1,"folders":[],"opens":["PNG",3]}')).toEqual({ folders: [], opens: ['png'] })
    expect(parseMirror('{"version":1,"folders":[],"opens":"png"}')).toEqual({ folders: [] })
    expect(parseMirror('{"version":1,"folders":[],"opens":[]}')).toEqual({ folders: [], opens: [] })
    for (const bad of ['', 'null', '[]', '{"version":1}', '{"version":"1","folders":[]}', '{"version":1,"folders":[{"path":7}]}']) expect(parseMirror(bad)).toBeUndefined()
  })

  test('inWatchedFolder: inside, not the folder itself, not a name that only starts alike', () => {
    expect(inWatchedFolder('/r/docs/a/b.png', ['/r/docs'], 'macos')).toBe(true)
    expect(inWatchedFolder('/r/docs', ['/r/docs'], 'macos')).toBe(false)
    expect(inWatchedFolder('/r/docs2/b.png', ['/r/docs'], 'macos')).toBe(false)
    expect(inWatchedFolder('/r/Docs/b.png', ['/r/docs'], 'macos')).toBe(false)
    expect(inWatchedFolder('/r/anything.png', ['/'], 'macos')).toBe(true)
    expect(inWatchedFolder('d:\\work\\a.png', ['D:\\Work\\'], 'windows')).toBe(true)
    expect(inWatchedFolder('//?/d:/x.png'.replace(/\//g, '\\'), ['D:\\'], 'windows')).toBe(true)
  })

  test('opensInRaven: documents always; another file by extension (any case) and folder; nothing without opens', () => {
    const mirror = parseMirror(MIRROR_OPENS)
    expect(opensInRaven('/elsewhere/x.MD', 'macos', undefined)).toBe(true)
    expect(opensInRaven('/r/docs/SHOT.PNG', 'macos', mirror)).toBe(true)
    expect(opensInRaven('/r/docs/noextension', 'macos', mirror)).toBe(false)
    expect(opensInRaven('/r/docs/shot.png', 'macos', parseMirror(MIRROR_OLD))).toBe(false)
    expect(opensInRaven('/r/docs/shot.png', 'macos', undefined)).toBe(false)
  })
})

test('preserves a path ending in a space', () => {
  expect(parseOffer({ files: [{ path: '/tmp/report.md ', label: 'Report' }] })).toEqual({ offered: [{ path: '/tmp/report.md ', label: 'Report' }] })
})
