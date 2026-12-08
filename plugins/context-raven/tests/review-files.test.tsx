// What these tests guard: a file the agent offered must reach the row, a click must open THAT
// file with the right app and take it out of the row, and nothing the agent did not offer (or
// that does not exist) may appear. They drive the real hooks (offer → band → press).
// Not tested here (checked by hand in a real session): how a live terminal paints the row, and
// that macOS really brings Context Raven up.

import { describe, expect, test } from 'claude-code/testing'
import type { On } from 'claude-code'

import { addOffered, labelsFor, MAX_FILES, MAX_LABEL, MAX_ROW_TEXT, openCommands, parseOffer, rowTexts } from '../hooks/register'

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

/** The engine beneath the plugin: which files exist, and every command the plugin ran. */
function world(on: On, existing: string[] = [MOCK, REPORT, SHOT], failRaven = false, dirs: string[] = []) {
  const runs: string[][] = []
  const toasts: string[] = []
  const present = new Set(existing)
  on('tool.register', ($, e) => ({ value: { name: `mcp__context-raven__${(e as { name: string }).name}` } }) as never)
  on('fs.exists', ($, e) => ({ value: present.has((e as { path: string }).path) || dirs.includes((e as { path: string }).path) }) as never)
  on('fs.stat', ($, e) => {
    const path = (e as { path: string }).path
    if (present.has(path)) return { value: { kind: 'file', size: 1, mtimeMs: 0, isLink: false, realPath: path } } as never
    if (dirs.includes(path)) return { value: { kind: 'dir', size: 0, mtimeMs: 0, isLink: false, realPath: path } } as never
    throw new Error(`ENOENT: ${path}`)
  })
  on('process.run', ($, e) => {
    runs.push([...((e as { argv: string[] }).argv)])
    return { value: { exitCode: failRaven && runs.length === 1 ? 1 : 0, stdout: '', stderr: '' } } as never
  })
  on('ui.toast', ($, e) => {
    toasts.push(String((e as { text?: unknown }).text ?? ''))
    return { value: undefined } as never
  })
  on('session.info', () => ({ value: { platform: 'macos' } }) as never)
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('prompt.compose', () => ({ sections: [{ id: 'core', text: 'core', scope: 'session' }] }) as never)
  on('tool.offer', () => ({ isOffered: true }) as never)
  return { runs, toasts, present }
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
    expect(kept[kept.length - 1]?.path).toBe(`/r/f${MAX_FILES + 2}.md`)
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

test('preserves a path ending in a space', () => {
  expect(parseOffer({ files: [{ path: '/tmp/report.md ', label: 'Report' }] })).toEqual({ offered: [{ path: '/tmp/report.md ', label: 'Report' }] })
})
