# Writing files for Context Raven

Read this when you create or substantially edit a Markdown or HTML file that the user
reads in Context Raven. Use these features where they help the reader; do not add them
for their own sake. The full reference is the public manual at https://www.contextraven.com/docs.

## Markdown

Context Raven renders GitHub Flavored Markdown plus:

- **Diagrams:** a fenced ```` ```mermaid ```` block.
- **Math:** inline `$…$`, display `$$…$$`, or a fenced ```` ```math ```` block.
- **Charts and tables from data:** a fenced ```` ```data ```` block holding YAML.
  `type` is required: `bar`, `line` or `area` take `data:` as a list of `{label, value}`;
  `stacked-bar` takes `series:` as a list of `{name, data: [{label, value}]}` with the same
  labels in the same order; `table` takes `columns:` (strings) and `rows:` (lists of cells).
  Optional `title:`. An invalid block shows as plain code, never lost.
  https://www.contextraven.com/docs/charts-and-data-blocks
- **Links between notes:** `[[note]]`, `[[note|text]]`, `[[note#Heading]]`. On macOS a
  relative link such as `../docs/plan.md` opens the file inside or outside watched folders;
  on Windows only within the same watched folder.
- Task lists (`- [ ]`), footnotes (`[^1]`), tables with alignment, YAML frontmatter between
  `---` lines, HTML comments. Definition lists are not supported.

The app saves only the lines the user changed, so your formatting survives as written.

## HTML pages

Context Raven shows a local `.html` file read-only in a sandboxed frame.

**Before you write a dashboard-style page** (stats, charts, tables), download the style guide and
follow it. It is public and needs no sign-in:

```sh
curl -fsSL https://api.contextraven.com/api/public/dashboard-style
```

(On Windows PowerShell use `curl.exe`.) The guide already contains the Context Raven kit (CSS and
theme handling) inside its skeleton for a local file: copy the skeleton as it is and add your
content. The kit lets the page scroll itself and follows the system light or dark setting.
For the icon set, a full worked example and good/bad pairs, also fetch
`https://api.contextraven.com/api/public/dashboard-style/examples`. In Codex, these commands need
network access. If the sandbox blocks a command (HTTP 000 or a DNS resolution failure), ask the user
to approve running the same command outside the sandbox, then run it. If a fetch still fails, use the
rules below instead.

The rules below are the short version, and they apply to every HTML page:

- **One self-contained file:** inline CSS and JavaScript; the page should work offline.
- **Light and dark:** the app shows the page the way a browser does and sends it no theme
  message, so follow the system: define colours as CSS custom properties for both themes,
  selected by `@media (prefers-color-scheme: dark)`.
- **Scrolling:** the page scrolls itself. Do not set `overflow:hidden` on `html` or `body`.
- **SVG colours:** set `fill`/`stroke` through CSS (`style` or a class), not `var()` inside an
  SVG attribute, which does not resolve there.
- **Motion:** keep animations short and subtle; honour `prefers-reduced-motion` per animation,
  never with a blanket rule that disables every animation.
- Links inside the page do not navigate in the desktop app; put essential content on the page.
