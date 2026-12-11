// What these tests guard: a file the agent offered must reach the row, a click must open THAT
// file with the right app and take it out of the row, and nothing the agent did not offer (or
// that does not exist) may appear. They drive the real hooks (offer → band → press).
// Also: a page on a local development server must reach the row only from an address on this
// machine or a name reserved for local development (those go wherever the hosts file or DNS points
// them), and open in the browser. Files follow the app's supported formats and per-kind settings.
// Not tested here (checked by hand in a real session): how a live terminal paints the row, and
// that macOS really brings Context Raven up.

import { describe, expect, test } from 'claude-code/testing'
import type { On } from 'claude-code'

import {
  addOffered, labelsFor, MAX_FILES, MAX_LABEL, MAX_PAGES, MAX_ROW_TEXT, mirrorLocation, openCommands, opensInRaven, parseLocalUrl, parseMirror, parseOffer, plainPath, rowTexts, urlCommand,
} from '../hooks/register'
import { MIRROR_KINDS } from './open-mirror'

const OFFER = 'mcp__context-raven__offer'
const BAND = {
  plugin: 'context-raven',
  component: 'AbovePrompt',
  requestId: 'band',
  surface: 'terminal',
  props: { hasSurvey: false, isCollapsed: false, isWorking: false, maxRows: 10, bodyColumns: 80, scroll: { offset: 0, bodyRows: 10 }, view: {} },
} as const

const MOCK = '/r/docs/review/2026-12-06-mock.html'
const REPORT = '/r/docs/review/2026-12-06-report.md'
const SHOT = '/r/docs/review/shot.png'

/** What the mirror (`watched-folders.json`) holds in the app that knows `opens`, and in the older one that does not; the shape the app writes. */
const MIRROR_OPENS = '{"version":1,"updatedAt":"2026-12-10T10:00:00.000Z","folders":[{"name":"docs","path":"/r/docs"},{"name":"Shared","path":"/r/shared","addedBy":"link"}],"opens":["html","md","png","mp4"]}'
const MIRROR_OLD = '{"version":1,"updatedAt":"2026-12-10T10:00:00.000Z","folders":[{"name":"docs","path":"/r/docs"},{"name":"Shared","path":"/r/shared","addedBy":"link"}]}'
const MAC_MIRROR = '/Users/ann/Library/Application Support/com.contextraven.desktop/watched-folders.json'
const MAC_PREFERENCES = '/Users/ann/Library/Application Support/com.contextraven.desktop/open-preferences.json'
const preferences = (...off: string[]) => JSON.stringify({ version: 1, off })

type Setup = {
  /** The text of the mirror at the location the app writes it for this platform (or at CONTEXT_RAVEN_MIRROR); none: the file is absent. */
  mirror?: string
  preferences?: string
  preferencesAt?: string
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
  const registered: { name: string; description: string; isDeferred?: boolean }[] = []
  on('tool.register', ($, e) => {
    registered.push(e as never)
    return { value: { name: `mcp__context-raven__${(e as { name: string }).name}` } } as never
  })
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
    if (path === (setup.preferencesAt ?? MAC_PREFERENCES) && setup.preferences !== undefined) return { value: setup.preferences } as never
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
  on('tool.offer', () => ({ isOffered: true }) as never)
  return { runs, toasts, present, reads, registered }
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

  test('the tool is always in the prompt, and its description carries the row-text guidance', async ($, on) => {
    // The guidance is no longer a system prompt section: an organization's required plugin skips
    // every user plugin's prompt.compose hook (Claude Code 2.1.341), so it must live here.
    // MUTATION: drop either sentence from OFFER_DESCRIPTION, or set isDeferred: true → red.
    const w = world(on)
    await start($)
    const tool = w.registered.find(one => one.name === 'offer')
    expect(tool?.isDeferred).toBe(false)
    expect(tool?.description).toContain("For English, omit heading and hide to use View: and Hide; otherwise give those texts in the user's language.")
    expect(tool?.description).toContain('Give different heading or hide text in the offer when requested.')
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
const ZIP = '/r/docs/review/archive.zip'
const OUTSIDE = '/elsewhere/pic.png'
const ALL = [MOCK, REPORT, SHOT, ZIP, OUTSIDE]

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

  test('the tool description tells the agent to offer the dev server it started', async ($, on) => {
    // MUTATION: drop the dev-server sentence from OFFER_DESCRIPTION → no "development server" in it, red.
    const w = world(on)
    await start($)
    const text = w.registered.find(one => one.name === 'offer')?.description ?? ''
    expect(text).toContain('When you have started a local development server')
    expect(text).toContain('give `url` in place of `path`')
  })
})

const page = (n: number, label = `Page ${n}`) => ({ url: `http://localhost:${5170 + n}/`, label })
const pageKey = (n: number) => devButton(`http://localhost:${5170 + n}/`)

describe('how many pages the row holds', () => {
  test('a page past the limit pushes the oldest page out, and the files stay', async ($, on) => {
    // MUTATION: addOffered without the MAX_PAGES filter → Page 1 stays in the row (4 pages), red.
    world(on)
    await start($)
    await offer($, [M, page(1)])
    for (const n of [2, 3, 4]) await offer($, [page(n)])
    const ui = await band($)
    expect(await ui.find(pageKey(1))).toBeUndefined()
    for (const n of [2, 3, 4]) expect(await ui.find(pageKey(n))).toBeDefined()
    expect(await ui.find({ key: `file:${MOCK}` })).toBeDefined()
    expect(MAX_PAGES).toBe(3)
  })

  test('the tool description tells the agent both limits', async ($, on) => {
    // MUTATION: drop the limits sentence from OFFER_DESCRIPTION → the text no longer names 3 pages or 12 entries, red.
    const w = world(on)
    await start($)
    const text = w.registered.find(one => one.name === 'offer')?.description ?? ''
    expect(text).toContain(`at most ${MAX_PAGES} pages`)
    expect(text).toContain(`at most ${MAX_FILES} entries`)
  })

  test('one call with more pages than the limit is refused, and nothing in it is offered', async ($, on) => {
    // MUTATION: drop the page count check in parseOffer → the call is accepted, `refused` false (Page 1 is then pushed out by the cap).
    world(on)
    await start($)
    expect(refused(await offer($, [M, page(1), page(2), page(3), page(4)]))).toBe(true)
    const ui = await band($)
    expect(await ui.find({ key: `file:${MOCK}` })).toBeUndefined()
    expect(await ui.find(pageKey(1))).toBeUndefined()
    // The same page named twice counts once: three distinct pages are fine.
    expect(refused(await offer($, [page(1), page(2), page(2), page(3)]))).toBe(false)
  })

  test('the same page offered again, in any spelling, replaces its entry and moves to the end', async ($, on) => {
    // MUTATION: parseLocalUrl returning the text as given instead of the parsed address → two entries for one page, red.
    world(on)
    await start($)
    await offer($, [{ url: 'http://localhost:5173', label: 'First' }, { url: 'http://localhost/a', label: 'Default port' }])
    await offer($, [{ url: 'HTTP://LOCALHOST:5173/', label: 'Second' }, { url: 'http://localhost:80/a', label: 'Default port again' }])
    const ui = await band($)
    expect((await ui.find(devButton('http://localhost:5173/')))?.text).toBe('Second')
    expect((await ui.find(devButton('http://localhost/a')))?.text).toBe('Default port again')
    expect(await ui.find({ type: 'Button', text: /^First$/ })).toBeUndefined()
    expect(await ui.find({ type: 'Button', text: /^Default port$/ })).toBeUndefined()
  })

  test('a different query or fragment is a different page', async ($, on) => {
    // MUTATION: dropping search and hash from the identity of a page → two of these three collapse into one, red.
    world(on)
    await start($)
    await offer($, [{ url: 'http://localhost:5173/x?tab=1', label: 'One' }, { url: 'http://localhost:5173/x?tab=2', label: 'Two' }, { url: 'http://localhost:5173/x?tab=2#top', label: 'Three' }])
    const ui = await band($)
    for (const label of ['One', 'Two', 'Three']) expect(await ui.find({ type: 'Button', text: label })).toBeDefined()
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

  test('a listed extension outside every watched folder opens in Context Raven', async ($, on) => {
    const w = world(on, ALL, false, [], { mirror: MIRROR_OPENS })
    await press($, OUTSIDE)
    expect(w.runs).toEqual([MAC_OPEN_RAVEN(OUTSIDE)])
  })

  test('an extension the app does not list goes to the default app, even inside a watched folder', async ($, on) => {
    // MUTATION: drop the extension check → archive.zip goes to Context Raven, red.
    const w = world(on, ALL, false, [], { mirror: MIRROR_OPENS })
    await press($, ZIP)
    expect(w.runs).toEqual([['open', ZIP]])
  })

  test('a mirror without `opens` (an older app) sends a PNG to the default app', async ($, on) => {
    // MUTATION: a missing `opens` read as "everything" → Context Raven opens the PNG, red.
    const w = world(on, ALL, false, [], { mirror: MIRROR_OLD })
    await press($, SHOT)
    expect(w.runs).toEqual([['open', SHOT]])
  })

  test('a malformed folder entry leaves routing by opens intact', async ($, on) => {
    const mirror = '{"version":1,"folders":[{"name":"docs","path":"/r/docs"},{"name":"x"}],"opens":["png"]}'
    const w = world(on, ALL, false, [], { mirror })
    await press($, OUTSIDE)
    expect(w.runs).toEqual([MAC_OPEN_RAVEN(OUTSIDE)])
  })

  const unreadable: [string, string | undefined][] = [
    ['absent', undefined],
    ['cut off', '{"version":1,"folders":['],
    ['another version', '{"version":2,"folders":[{"name":"docs","path":"/r/docs"}],"opens":["png"]}'],
  ]
  for (const [what, mirror] of unreadable) {
    test(`a mirror that is ${what} keeps the default app for a PNG, and Markdown still opens in Context Raven`, async ($, on) => {
      const w = world(on, ALL, false, [], { mirror })
      await start($)
      await offer($, [item(SHOT, 'Pic'), R])
      const ui = await band($)
      await ui.press({ key: `file:${SHOT}` })
      await ui.press({ key: `file:${REPORT}` })
      expect(w.runs).toEqual([['open', SHOT], MAC_OPEN_RAVEN(REPORT)])
    })
  }

  test('a legacy mirror ignores all off settings and keeps Markdown, HTML and listed media in Context Raven', async ($, on) => {
    const OUT_MD = '/elsewhere/notes.markdown'
    const OUT_HTML = '/elsewhere/view.htm'
    const w = world(on, [...ALL, OUT_MD, OUT_HTML], false, [], {
      mirror: MIRROR_OPENS, preferences: preferences('html', 'images', 'video-audio', 'yaml-json'),
    })
    await start($)
    await offer($, [item(OUT_MD, 'Notes'), item(OUT_HTML, 'Page'), S])
    const ui = await band($)
    await ui.press({ key: 'file:' + OUT_MD })
    await ui.press({ key: 'file:' + OUT_HTML })
    await ui.press({ key: 'file:' + SHOT })
    expect(w.runs).toEqual([MAC_OPEN_RAVEN(OUT_MD), MAC_OPEN_RAVEN(OUT_HTML), MAC_OPEN_RAVEN(SHOT)])
    expect(w.reads).toEqual([MAC_MIRROR, MAC_MIRROR])
  })

  test('the click reads the current preference beside the overridden mirror', async ($, on) => {
    const setup: Setup = {
      mirror: MIRROR_KINDS,
      env: { CONTEXT_RAVEN_MIRROR: '/tmp/view-settings/custom-mirror.json' },
      preferencesAt: '/tmp/view-settings/open-preferences.json',
    }
    const w = world(on, ALL, false, [], setup)
    await start($)
    await offer($, [S])
    const ui = await band($)
    expect(w.reads).toEqual([])
    setup.preferences = preferences('images')
    await ui.press({ key: 'file:' + SHOT })
    expect(w.runs).toEqual([['open', SHOT]])
    expect(w.reads).toEqual(['/tmp/view-settings/custom-mirror.json', '/tmp/view-settings/open-preferences.json'])
  })

  const routing: [string, string | undefined, string[], string[]][] = [
    ['missing preferences keep images on', undefined, [SHOT], [SHOT]],
    ['malformed preferences keep images on', '{"version":1,"off":["images"],}', [SHOT], [SHOT]],
    ['another preference version keeps images on', '{"version":2,"off":["images"]}', [SHOT], [SHOT]],
    ['a malformed off array keeps images on', '{"version":1,"off":["images",42]}', [SHOT], [SHOT]],
    ['an unknown off id leaves all kinds on', preferences('future-kind'), [SHOT, MOCK], [SHOT, MOCK]],
    ['HTML follows its switch and Markdown stays in Context Raven', preferences('html'), [MOCK, REPORT], [REPORT]],
    ['audio and YAML follow the app kind mapping', preferences('video-audio', 'yaml-json'), ['/r/clip.WAV', '/r/config.yml', SHOT], [SHOT]],
    ['enabled YAML and JSON go to Context Raven', preferences(), ['/r/config.yaml', '/r/config.json'], ['/r/config.yaml', '/r/config.json']],
  ]
  for (const [claim, saved, paths, ravenPaths] of routing) {
    test(claim, async ($, on) => {
      const w = world(on, paths, false, [], { mirror: MIRROR_KINDS, preferences: saved })
      await start($)
      await offer($, paths.map(path => item(path, path)))
      const ui = await band($)
      for (const path of paths) await ui.press({ key: 'file:' + path })
      expect(w.runs).toEqual(paths.map(path => ravenPaths.includes(path) ? MAC_OPEN_RAVEN(path) : ['open', path]))
    })
  }

  test('HTML with kinds still needs to be in the advertised opens list', async ($, on) => {
    const mirror = JSON.stringify({ ...JSON.parse(MIRROR_KINDS), opens: ['md'] })
    const w = world(on, ALL, false, [], { mirror })
    await press($, MOCK)
    expect(w.runs).toEqual([['open', MOCK]])
  })

  test('an empty kinds map keeps legacy HTML routing', async ($, on) => {
    const mirror = '{"version":1,"opens":["md"],"kinds":{}}'
    const w = world(on, ALL, false, [], { mirror, preferences: preferences('html') })
    await press($, MOCK)
    expect(w.runs).toEqual([MAC_OPEN_RAVEN(MOCK)])
  })

  test('a link to media is judged by the real extension and opened by the real path', async ($, on) => {
    const LINKED = '/r/link/shot.link'
    const w = world(on, [...ALL, LINKED], false, [], { mirror: MIRROR_OPENS, real: { [LINKED]: SHOT } })
    await press($, LINKED)
    expect(w.runs).toEqual([MAC_OPEN_RAVEN(SHOT)])
  })

  test('the default app gets the offered path for a link to an unlisted extension', async ($, on) => {
    const LINKED = '/r/docs/review/outside.png'
    const w = world(on, [...ALL, LINKED], false, [], { mirror: MIRROR_OPENS, real: { [LINKED]: ZIP } })
    await press($, LINKED)
    expect(w.runs).toEqual([['open', LINKED]])
  })

  test('whether a file is a document is judged on where it really is, not on the name of the link', async ($, on) => {
    // MUTATION: `routeToRaven` and `opensInRaven` testing the offered path for a document → x.png (really notes.md) goes to the default app, red.
    const PNG_LINK = '/elsewhere/x.png'
    const NOTES = '/elsewhere/notes.md'
    const w = world(on, [...ALL, PNG_LINK], false, [], { mirror: MIRROR_OPENS, real: { [PNG_LINK]: NOTES } })
    await press($, PNG_LINK)
    expect(w.runs).toEqual([MAC_OPEN_RAVEN(NOTES)])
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

  test('on Windows APPDATA provides both files and each click uses the current preference', async ($, on) => {
    const FILE = 'C:\\Users\\ann\\proj\\Shots\\Shot.PNG'
    const OTHER = 'C:\\Users\\ann\\proj2\\x.png'
    const preferencesAt = 'C:\\Users\\ann\\AppData\\Roaming\\com.contextraven.desktop\\open-preferences.json'
    const setup: Setup = { platform: 'windows', mirror: MIRROR_KINDS, preferencesAt }
    const w = world(on, [FILE, OTHER], false, [], setup)
    await start($)
    await offer($, [item(FILE, 'Shot'), item(OTHER, 'Other')])
    const ui = await band($)
    await ui.press({ key: `file:${FILE}` })
    setup.preferences = preferences('images')
    await ui.press({ key: `file:${OTHER}` })
    const mirrorAt = 'C:\\Users\\ann\\AppData\\Roaming\\com.contextraven.desktop\\watched-folders.json'
    expect(w.reads).toEqual([mirrorAt, preferencesAt, mirrorAt, preferencesAt])
    expect(w.runs.map(run => [run[0], run[3]?.endsWith('/skills/context-raven/scripts/open.ps1') ?? false, run.at(-1)])).toEqual([
      ['powershell.exe', true, FILE],
      ['rundll32.exe', false, OTHER],
    ])
  })

  test('on Windows a file on a mapped drive is judged and opened by its UNC path, without the long-path prefix', async ($, on) => {
    // MUTATION: `plainPath` leaving `\\?\UNC\` as it is → the opener receives the prefix, red.
    const MAPPED = 'Z:\\Shot.png'
    const mirror = '{"version":1,"folders":[{"name":"proj","path":"\\\\\\\\srv\\\\share\\\\proj"}],"opens":["png"]}'
    const w = world(on, [MAPPED], false, [], { platform: 'windows', mirror, real: { [MAPPED]: '\\\\?\\UNC\\srv\\share\\proj\\Shot.png' } })
    await press($, MAPPED)
    expect(w.runs.map(run => [run[0], run.at(-1)])).toEqual([['powershell.exe', '\\\\srv\\share\\proj\\Shot.png']])
  })

  test('on Linux there is no app, so the mirror is not read and the default app opens the file', async ($, on) => {
    // MUTATION: drop the macOS-or-Windows gate in routeToRaven → the mirror at CONTEXT_RAVEN_MIRROR is read and Context Raven's opener runs, red.
    const w = world(on, ALL, false, [], { platform: 'linux', mirror: MIRROR_OPENS, env: { CONTEXT_RAVEN_MIRROR: '/tmp/test-mirror.json' } })
    await press($, SHOT)
    expect(w.runs).toEqual([['xdg-open', SHOT]])
    expect(w.reads).toEqual([])
  })

  test('Linux clicks hand Markdown and HTML to open.sh', async ($, on) => {
    const w = world(on, ALL, false, [], { platform: 'linux' })
    await start($)
    await offer($, [R, M])
    const ui = await band($)
    await ui.press({ key: 'file:' + REPORT })
    await ui.press({ key: 'file:' + MOCK })
    expect(w.runs.map(([shell, script, path]) => [shell, script?.endsWith('/skills/context-raven/scripts/open.sh'), path]))
      .toEqual([['sh', true, REPORT], ['sh', true, MOCK]])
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

  test('addOffered: pages count toward MAX_FILES, the newest MAX_PAGES pages stay, files are never dropped for a page', () => {
    const files = Array.from({ length: MAX_FILES - MAX_PAGES }, (_, i) => item(`/r/f${i}.md`, `F${i}`))
    const pages = [1, 2, 3].map(n => page(n))
    const full = addOffered(files, pages)
    expect(full).toEqual([...files, ...pages])
    // A fourth page: the oldest page goes, every file stays.
    expect(addOffered(full, [page(4)])).toEqual([...files, page(2), page(3), page(4)])
    // A file past the cap: the oldest entry goes, a page counts like a file.
    expect(addOffered(full, [item('/r/new.md', 'New')])).toEqual([...files.slice(1), ...pages, item('/r/new.md', 'New')])
    // Offering a page already in the row moves it to the end with its new label and does not push another out.
    expect(addOffered(pages, [page(1, 'Again')])).toEqual([page(2), page(3), page(1, 'Again')])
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
    expect(openCommands(path, 'windows', '/plugin', true).preferred.slice(-1)).toEqual([path])
    expect(openCommands(path, 'windows', '/plugin', true).fallback?.slice(-1)).toEqual([path])
    expect(openCommands('/x.md', 'linux', '/plugin', true).preferred.slice(-1)).toEqual(['/x.md'])
    expect(openCommands('/x.png', 'linux', '/plugin', false).preferred).toEqual(['xdg-open', '/x.png'])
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

  test('parseMirror lowercases opens and ignores folders', () => {
    expect(parseMirror(MIRROR_OPENS)).toEqual({ opens: ['html', 'md', 'png', 'mp4'] })
    expect(parseMirror(MIRROR_OLD)).toEqual({})
    expect(parseMirror('{"version":1,"opens":["PNG",3]}')).toEqual({ opens: ['png'] })
    expect(parseMirror('{"version":1,"folders":null,"opens":["png"]}')).toEqual({ opens: ['png'] })
    expect(parseMirror('{"version":1,"folders":[],"opens":"png"}')).toEqual({})
    expect(parseMirror('{"version":1,"folders":[],"opens":[]}')).toEqual({ opens: [] })
    for (const bad of ['', 'null', '[]', '{"version":"1","folders":[]}']) expect(parseMirror(bad)).toBeUndefined()
  })

  test('plainPath: a long-path prefix is dropped as the app drops it', () => {
    expect(plainPath('\\\\?\\UNC\\srv\\share\\a.png', 'windows')).toBe('\\\\srv\\share\\a.png')
    expect(plainPath('\\\\?\\C:\\proj\\a.png', 'windows')).toBe('C:\\proj\\a.png')
    expect(plainPath('\\\\srv\\share\\a.png', 'windows')).toBe('\\\\srv\\share\\a.png')
    expect(plainPath('/r/\\\\?\\x', 'macos')).toBe('/r/\\\\?\\x')
  })

  test('opensInRaven: legacy Markdown and HTML defaults and case-insensitive extensions', () => {
    const mirror = parseMirror(MIRROR_OPENS)
    for (const one of [mirror, parseMirror(MIRROR_OLD), parseMirror('{"version":1,"folders":[],"opens":[]}'), undefined]) {
      expect(opensInRaven('/elsewhere/x.MD', one)).toBe(true)
      expect(opensInRaven('/elsewhere/x.HTML', one)).toBe(true)
    }
    expect(opensInRaven('/r/docs/SHOT.PNG', mirror)).toBe(true)
    expect(opensInRaven('/r/docs/noextension', mirror)).toBe(false)
    expect(opensInRaven('/r/docs/shot.png', parseMirror(MIRROR_OLD))).toBe(false)
    expect(opensInRaven('/r/docs/shot.png', undefined)).toBe(false)
  })
})

test('preserves a path ending in a space', () => {
  expect(parseOffer({ files: [{ path: '/tmp/report.md ', label: 'Report' }] })).toEqual({ offered: [{ path: '/tmp/report.md ', label: 'Report' }] })
})
