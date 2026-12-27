import { execFileSync } from 'node:child_process'
import { mkdir, readFile, readdir, writeFile } from 'node:fs/promises'
import { dirname, join, relative } from 'node:path'

const repo = process.cwd()
const checkOnly = process.argv.includes('--check')

// Another release lays diagrams out differently, so every committed SVG would
// look stale. Change this and re-render everything together.
const D2_VERSION = '0.7.1'

const themes = {
  light: 0,
  dark: 200,
}

async function walk(dir, files = []) {
  for (const entry of await readdir(join(repo, dir), { withFileTypes: true })) {
    const path = `${dir}/${entry.name}`
    if (entry.isDirectory()) await walk(path, files)
    else if (entry.name.endsWith('.d2')) files.push(path)
  }
  return files
}

function metadata(source, text) {
  const values = {}
  for (const line of text.split('\n')) {
    const match = line.match(/^#\s*@([a-z-]+)\s+(.+)\s*$/)
    if (match) values[match[1]] = match[2].trim()
  }
  if (!values.light || !values.dark) {
    throw new Error(`${source} must declare # @light and # @dark outputs`)
  }
  return {
    source,
    layout: values.layout || 'elk',
    pad: values.pad || '64',
    outputs: {
      light: values.light,
      dark: values.dark,
    },
  }
}

function requireD2() {
  let version = 'none'
  try {
    version = execFileSync('d2', ['version'], {
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'pipe'],
    }).trim().replace(/^v/, '')
  } catch {
    // Reported below as version "none".
  }
  if (version !== D2_VERSION) {
    throw new Error(`D2 ${D2_VERSION} is required and ${version} was found. Run this through mise: \`mise x d2@${D2_VERSION} -- bun run ${checkOnly ? 'check:d2' : 'media:d2'}\`.`)
  }
}

function renderD2(diagram, themeId) {
  return execFileSync(
    'd2',
    [`--layout=${diagram.layout}`, `--theme=${themeId}`, `--pad=${diagram.pad}`, '--no-xml-tag', diagram.source, '-'],
    {
      cwd: repo,
      encoding: 'utf8',
      maxBuffer: 24 * 1024 * 1024,
      stdio: ['ignore', 'pipe', 'pipe'],
    }
  )
}

function postProcessSvg(svg, mode) {
  if (/prefers-color-scheme/.test(svg)) {
    throw new Error('D2 output must be fixed-theme SVG, not prefers-color-scheme SVG. Use --theme, not --dark-theme.')
  }
  if (!svg.includes('data-d2-version=')) {
    throw new Error('Expected a D2-generated SVG.')
  }

  const style = `max-width:100%;height:auto;display:block;color-scheme:only ${mode}`
  return svg
    .replace('<svg ', `<svg style="${style}" `)
    // Release builds write v0.7.1 where Homebrew's write 0.7.1.
    .replace(/data-d2-version="v/, 'data-d2-version="')
    .trim() + '\n'
}

// Homebrew's D2 stamps 0.7.1 where the release binary stamps v0.7.1.
function splitVersion(svg) {
  const stamp = /data-d2-version="v?([^"]*)"/
  return [svg.match(stamp)?.[1], svg.replace(stamp, '')]
}

function checkCurrent(output, existing, rendered) {
  const [existingVersion, existingSvg] = splitVersion(existing)
  const [version, svg] = splitVersion(rendered)
  if (existingSvg === svg) return
  if (existingVersion !== version) {
    throw new Error(`${output} was rendered by D2 ${existingVersion} and this is D2 ${version}, which draws differently. Check with D2 ${existingVersion}, or re-render everything with \`bun run media:d2\`.`)
  }
  throw new Error(`${output} is stale. Run \`bun run media:d2\`.`)
}

requireD2()

const diagrams = []
for (const source of await walk('diagrams/d2')) {
  const text = await readFile(join(repo, source), 'utf8')
  diagrams.push(metadata(source, text))
}

const outputsSeen = new Set()

for (const diagram of diagrams) {
  execFileSync('d2', ['validate', diagram.source], {
    cwd: repo,
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
  })

  for (const [mode, output] of Object.entries(diagram.outputs)) {
    const outputPath = join(repo, output)
    const relativeOutput = relative(repo, outputPath)
    if (outputsSeen.has(relativeOutput)) {
      throw new Error(`Multiple D2 sources render ${relativeOutput}`)
    }
    outputsSeen.add(relativeOutput)

    const svg = postProcessSvg(renderD2(diagram, themes[mode]), mode)
    if (checkOnly) {
      checkCurrent(output, await readFile(outputPath, 'utf8'), svg)
      console.log(`checked ${output}`)
      continue
    }

    await mkdir(dirname(outputPath), { recursive: true })
    await writeFile(outputPath, svg)
    console.log(`generated ${output}`)
  }
}
