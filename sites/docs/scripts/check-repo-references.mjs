// Checks that what the pages tell a reader to run, open or edit still exists in
// this repository: Make targets and variables, script flags, repo paths, GitHub
// links to this repo, page links and anchors, workflow options, the navigation,
// and versions. Conflict markers left in a page are reported too.
import { existsSync, readdirSync, readFileSync, realpathSync, statSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { dirname, join, normalize, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

import {
  acceptedFlags,
  bareNamesIn,
  conflictMarkers,
  endsSomePath,
  onlyPreviews,
  pinnedVersions,
  previewsByDefault,
  programIn,
  promptLines,
  prosePathsIn,
  relativePathsIn,
  simpleCommands,
  staleVersions,
  unknownFlags,
} from './reference-rules.mjs'

const site = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const repo = resolve(site, '../..')
const contentRoot = join(site, 'content')

export function walk(dir, files = []) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const path = join(dir, entry.name)
    if (entry.isDirectory()) walk(path, files)
    else files.push(path)
  }
  return files
}

// Tracked files plus new, unignored ones, so a page and the file it describes
// can be added together. Generated paths stay out.
function repoPaths() {
  const files = execFileSync('git', ['ls-files', '--cached', '--others', '--exclude-standard'], {
    cwd: repo,
    encoding: 'utf8',
    maxBuffer: 32 * 1024 * 1024,
  })
    .split('\n')
    .filter(file => file && existsSync(join(repo, file)))
  const paths = new Set(files)
  for (const file of files) {
    for (let dir = dirname(file); dir !== '.'; dir = dirname(dir)) paths.add(dir)
  }
  return paths
}

export function expandBraces(text) {
  const match = text.match(/^(.*?)\{([^{}]*,[^{}]*)\}(.*)$/)
  if (!match) return [text]
  return match[2].split(',').flatMap(option => expandBraces(`${match[1]}${option}${match[3]}`))
}

// Fenced code with the language and starting line, and the prose around it.
export function splitPage(text) {
  const fences = []
  const prose = []
  let fence = null
  text.split('\n').forEach((line, index) => {
    const marker = line.match(/^\s*```(\S*)/)
    if (marker && !fence) fence = { language: marker[1], lines: [], start: index + 2 }
    else if (marker) {
      fences.push(fence)
      fence = null
    } else if (fence) fence.lines.push(line)
    else prose.push({ line, number: index + 1 })
  })
  return { fences, prose }
}

export function slug(heading) {
  return heading
    .trim()
    .toLowerCase()
    .replace(/[`*]/g, '')
    .replace(/[^\p{L}\p{N}\s_-]/gu, '')
    .replace(/\s/g, '-')
}

// Continued lines are one command; the number is where the command starts.
export function commandsIn(fence) {
  const commands = []
  let pending = ''
  let start = fence.start
  fence.lines.forEach((line, index) => {
    if (!pending) start = fence.start + index
    if (/\\$/.test(line)) {
      pending += `${line.slice(0, -1)} `
      return
    }
    commands.push({ text: (pending + line).replace(/(^|\s)#.*$/, '').trim(), number: start })
    pending = ''
  })
  return commands.filter(command => command.text)
}

// Reads targets from a Makefile and the .mk files it includes, without running
// make: evaluating one can call Docker or need a local .env.
export function makeSurface(file, seen = new Set()) {
  const surface = { targets: new Set(), text: '' }
  if (seen.has(file) || !existsSync(file)) return surface
  seen.add(file)
  const text = readFileSync(file, 'utf8').replace(/\\\n/g, ' ')
  surface.text += text
  for (const line of text.split('\n')) {
    const include = line.match(/^-?include\s+(.+)$/)
    if (include) {
      for (const raw of include[1].split(/\s+/)) {
        const stem = raw.replace('$(STAGE_LADDER_MK)', '../stage-ladder.mk').replace('$(VERIFY_SKILL)', 'skills/verify-platform')
        if (stem.includes('$')) continue
        const child = makeSurface(resolve(dirname(file), stem), seen)
        child.targets.forEach(target => surface.targets.add(target))
        surface.text += child.text
      }
    }
    const known = line.match(/^(?:MAKE_KNOWN_GOALS|VALID_STAGES|VALID_ACTIONS)\s*:?=\s*(.+)$/)
    const rule = line.match(/^([A-Za-z0-9_.%-][A-Za-z0-9_.% -]*):(?!=)/)
    for (const target of (known?.[1] ?? rule?.[1] ?? '').split(/\s+/)) {
      if (target && !target.includes('$')) surface.targets.add(target)
    }
  }
  return surface
}

const surfaces = new Map()
function surfaceFor(dir) {
  if (!surfaces.has(dir)) surfaces.set(dir, makeSurface(join(repo, dir, 'Makefile')))
  return surfaces.get(dir)
}

function hasTarget(surface, goal) {
  if (surface.targets.has(goal)) return true
  return [...surface.targets].some(target => {
    if (!target.includes('%')) return false
    const [before, after] = target.split('%')
    return goal.startsWith(before) && goal.endsWith(after)
  })
}

export function parseMake(text, cwd) {
  const words = text.split(/\s+/)
  const at = words.indexOf('make')
  if (at < 0 || words.slice(0, at).some(word => !/^(env|[A-Z_]+=.*)$/.test(word))) return null
  let dir = cwd
  const goals = []
  const variables = words.slice(0, at).filter(word => word.includes('=')).map(word => word.split('=')[0])
  for (let index = at + 1; index < words.length; index += 1) {
    const word = words[index]
    if (/^(\||\|\||&&|;|>|2>&1)$/.test(word)) break
    if (word === '-C') dir = normalize(join(cwd, words[(index += 1)] ?? ''))
    else if (/^[A-Z_]+=/.test(word)) variables.push(word.split('=')[0])
    else if (!word.startsWith('-')) goals.push(word)
  }
  return { dir, goals, variables }
}

const isPlaceholder = text => /[<>$]|\.\.\./.test(text)

export function checkMake(command, cwd, report) {
  for (const part of command.split(/\s*(?:&&|;)\s*/)) {
    const make = parseMake(part, cwd)
    if (!make || isPlaceholder(make.dir)) continue
    if (!existsSync(join(repo, make.dir, 'Makefile'))) {
      report(`no Makefile in ${make.dir}: ${part}`)
      continue
    }
    const surface = surfaceFor(make.dir)
    for (const goal of make.goals) {
      if (!isPlaceholder(goal) && !hasTarget(surface, goal)) report(`no target "${goal}" in ${make.dir}/Makefile`)
    }
    for (const name of make.variables) {
      // Terragrunt reads its own TG_ settings from the environment.
      if (name.startsWith('TG_')) continue
      if (!new RegExp(`\\b${name}\\b`).test(surface.text) && !usedInRepo(name)) report(`nothing reads ${name}: ${part}`)
    }
  }
}

const topLevel = new Set(readdirSync(repo).filter(name => statSync(join(repo, name)).isDirectory()))
// Written while the platform runs or builds, so never tracked.
const generated = /^tools\/platform-tui\/bin$|(^|\/)(\.run|\.state|\.next|node_modules|\.terraform|\.terragrunt-cache|public\/diagrams)(\/|$)|terraform\/kubernetes\/backend\.tf$/

// These look like repo paths and are not: directories of the policies repo inside
// the cluster, and an MCP method name.
const notRepoPaths = new Set(['apps/apim', 'apps/mcp', 'apps/argocd-apps', 'tools/list'])
// The Kubernetes journey asks the reader to create this workload.
const readerCreates = /(^|[/-])hello-platform([/.-]|$)/

export function repoPathsIn(text) {
  return (text.match(/(?:\.\/)?[A-Za-z0-9_.@{},*-]+(?:\/[A-Za-z0-9_.@{},*-]+)+\/?/g) ?? [])
    .map(path => path.replace(/^\.\//, '').replace(/[.,]+$/, '').replace(/\/$/, ''))
    .filter(path => topLevel.has(path.split('/')[0]) && !notRepoPaths.has(path) && !readerCreates.test(path))
}

function pathExists(path, paths) {
  return expandBraces(path).every(option => {
    if (generated.test(option)) return true
    if (!option.includes('*')) return paths.has(option)
    const pattern = new RegExp(`^${option.replace(/[.+?^$()|[\]\\]/g, '\\$&').replace(/\*/g, '[^/]*')}$`)
    return [...paths].some(candidate => pattern.test(candidate))
  })
}

// A page that quotes an image tag or a commit SHA must quote one the repo uses.
export function quotedPins(code) {
  return code.match(/\bdhi\.io\/[\w./-]+:[\w.-]+|\b[0-9a-f]{40}\b/g) ?? []
}

function usedInRepo(pin) {
  try {
    execFileSync('git', ['grep', '--quiet', '--fixed-strings', '-e', pin, '--', ':!sites/docs'], { cwd: repo })
    return true
  } catch {
    return false
  }
}

// A script's own text and that of the shell files it sources or hands over to.
const sources = new Map()
function sourceOf(path, paths, seen = new Set()) {
  if (sources.has(path)) return sources.get(path)
  if (seen.has(path)) return ''
  seen.add(path)
  const own = readFileSync(join(repo, path), 'utf8')
  let text = own
  for (const [, name] of own.matchAll(/^\s*(?:source|\.|exec)\s+.*?([\w./-]+\.sh)\b/gm)) {
    const clean = name.replace(/^[./]*/, '')
    const sibling = join(dirname(path), clean)
    const found = paths.has(sibling) ? sibling : [...paths].find(candidate => candidate === clean || candidate.endsWith(`/${clean}`))
    if (found) text += `\n${sourceOf(found, paths, seen)}`
  }
  sources.set(path, text)
  return text
}

// CWD is where the block has changed to; MENTION is code quoted in a sentence,
// where leaving out --execute is not an instruction to run it that way.
export function checkScripts(command, cwd, paths, report, mention = false) {
  for (const part of simpleCommands(command)) {
    const { program, words } = programIn(part)
    if (!program.includes('/') && !/\.(sh|py|mjs)$/.test(program)) continue
    const path = [normalize(join(cwd, program)), program].find(candidate => paths.has(candidate) && statSync(join(repo, candidate)).isFile())
    if (!path || !/\.(sh|py|mjs)$/.test(path)) continue
    const source = sourceOf(path, paths)
    const flags = acceptedFlags(source)
    if (/shell_cli_/.test(source)) for (const flag of ['--execute', '--dry-run', '--help', '-h']) flags.add(flag)
    for (const flag of unknownFlags(words, flags)) report(`${path} has no ${flag}`)
    if (!mention && previewsByDefault(source) && onlyPreviews(words)) report(`${path} only previews without --execute`)
  }
}

// The files that decide which version of something runs here.
function readPins(paths) {
  const holders = /(^|\/)(Dockerfile|[\w.-]+\.Dockerfile|compose[\w.-]*\.ya?ml|preload-images\.txt|hardened\.txt|toolchain-versions\.sh|mise\.toml)$|^terraform\/kubernetes\/variables\.tf$|^minimal\/(Makefile|apps\/charts\.yaml)$|^\.github\/workflows\/|^kubernetes\/kind\/targets\/kind\.tfvars$/
  return pinnedVersions([...paths].filter(path => holders.test(path) && !path.startsWith('experiments/') && statSync(join(repo, path)).isFile()).map(path => readFileSync(join(repo, path), 'utf8')))
}

function checkPages(paths, problems) {
  const pins = readPins(paths)
  const checkRelative = (code, cwd, say) => {
    for (const path of relativePathsIn(code, topLevel)) {
      if (generated.test(path) || readerCreates.test(path)) continue
      if (!expandBraces(path).every(option => paths.has(normalize(join(cwd, option))) || endsSomePath(option, paths))) say(`path is not in the repo: ${path}`)
    }
  }
  const pages = new Map()
  for (const file of walk(contentRoot).filter(file => file.endsWith('.mdx'))) {
    const text = readFileSync(file, 'utf8')
    const headings = splitPage(text).prose.map(({ line }) => line.match(/^#{1,6}\s+(.+)$/)?.[1]).filter(Boolean)
    const route = `/${relative(contentRoot, file).replace(/\.mdx$/, '').replace(/(^|\/)index$/, '')}`.replace(/(.)\/$/, '$1')
    pages.set(route, { file, text, anchors: new Set(headings.map(slug)) })
  }

  for (const [route, { file, text }] of pages) {
    const name = relative(repo, file)
    const report = number => message => problems.push(`${name}:${number}: ${message}`)
    const { fences, prose } = splitPage(text)

    for (const number of conflictMarkers(text)) report(number)('conflict marker')
    text.split('\n').forEach((line, index) => {
      for (const { version, owner } of staleVersions(line, pins)) {
        report(index + 1)(owner ? `${owner} is not pinned to ${version} here; it is ${[...pins.get(owner)].join(' or ')}` : `nothing here is pinned to ${version}`)
      }
    })

    prose.forEach(({ line, number }) => {
      const say = report(number)
      const targets = [...line.matchAll(/\]\(([^)\s]+)\)|href="([^"]+)"/g)].map(match => match[1] ?? match[2])
      for (const target of targets) {
        const source = target.match(/^https:\/\/github\.com\/nickromney\/platform\/(blob|tree)\/main\/([^#]+)/)
        if (source) {
          if (!pathExists(source[2], paths)) say(`linked file is not in the repo: ${source[2]}`)
        } else if (/^(\.|\/|#)/.test(target)) {
          const [path, anchor] = target.split('#')
          const destination = path ? join(path.startsWith('/') ? '/' : dirname(relative(contentRoot, file)) === '.' ? '/' : `/${dirname(relative(contentRoot, file))}`, path) : route
          const page = pages.get(destination.replace(/(.)\/$/, '$1'))
          if (!page) say(`no page at ${target}`)
          else if (anchor && !page.anchors.has(anchor)) say(`no heading for ${target}`)
        }
      }
      for (const path of prosePathsIn(line, topLevel)) {
        if (!generated.test(path) && !readerCreates.test(path) && !paths.has(path) && !endsSomePath(path, paths)) say(`path is not in the repo: ${path}`)
      }
      for (const [, code] of line.matchAll(/`([^`]+)`/g)) {
        checkMake(code, '.', say)
        for (const pin of quotedPins(code)) if (!usedInRepo(pin)) say(`nothing in the repo uses ${pin}`)
        if (!isPlaceholder(code)) {
          for (const path of repoPathsIn(code)) if (!pathExists(path, paths)) say(`path is not in the repo: ${path}`)
          checkRelative(code, '.', say)
          for (const name of bareNamesIn(code)) {
            if (!generated.test(name) && !readerCreates.test(name) && !endsSomePath(name, paths)) say(`nothing in the repo is named ${name}`)
          }
        }
        checkScripts(code, '.', paths, say, true)
      }
    })

    for (const block of fences) {
      if (!/^(bash|sh|shell|zsh|console|shell-session|text|make|hcl|yaml)?$/.test(block.language)) continue
      const fence = /^(console|shell-session)$/.test(block.language) ? promptLines(block) : block
      let cwd = '.'
      let cloned = false
      for (const { text: command, number } of commandsIn(fence)) {
        const say = report(number)
        for (const pin of quotedPins(command)) if (!usedInRepo(pin)) say(`nothing in the repo uses ${pin}`)
        checkWorkflowCommand(command, workflowOptions, workflowScript, say)
        // A subshell changes directory for itself only.
        const subshell = command.match(/^\((.*)\)$/)
        const outer = cwd
        for (const part of (subshell?.[1] ?? command).split(/\s*&&\s*/)) {
          if (/^git clone \S+\/platform\.git$/.test(part)) cloned = true
          const cd = part.match(/^cd\s+(\S+)$/)?.[1]
          if (cd) cwd = cloned && cd === 'platform' ? '.' : /^[~/$]/.test(cd) ? '\0' : normalize(join(cwd, cd))
          if (cd && cwd !== '\0' && cwd !== '.' && !pathExists(cwd, paths)) say(`directory is not in the repo: ${cwd}`)
          if (cwd !== '\0') checkMake(part, cwd, say)
          if (cwd !== '\0' && /^(bash|sh|shell|zsh|console|shell-session)$/.test(fence.language)) checkScripts(part, cwd, paths, say)
        }
        if (cwd !== '\0' && !isPlaceholder(command)) checkRelative(command, cwd, say)
        if (subshell) cwd = outer
        if (/^(bash|sh|shell|zsh|console|shell-session|text)$/.test(fence.language)) {
          for (const path of repoPathsIn(command)) {
            if (!isPlaceholder(path) && !pathExists(path, paths)) {
              // A path may be relative to where the block has changed to.
              if (cwd === '.' || !pathExists(normalize(join(cwd, path)), paths)) say(`path is not in the repo: ${path}`)
            }
          }
        }
        for (const [, script] of command.matchAll(/(?:^|[\s|])\.\/([A-Za-z0-9_./-]+)/g)) {
          const path = normalize(join(cwd, script))
          if (cwd !== '\0' && !pathExists(path, paths)) say(`script is not in the repo: ${path}`)
        }
      }
    }
  }
  return pages
}

const workflowOptions = JSON.parse(readFileSync(join(repo, 'kubernetes/workflow/options.json'), 'utf8'))
const workflowScript = readFileSync(join(repo, 'scripts/platform-workflow.sh'), 'utf8')

export function checkWorkflowCommand(command, options, script, report) {
  const at = command.indexOf('scripts/platform-workflow.sh')
  if (at < 0) return
  const words = command.slice(at).split(/\s+/).slice(1)
  words.forEach((word, index) => {
    if (!word.startsWith('--') || words[index + 1]?.includes('$')) return
    if (!['--execute', '--dry-run', '--help'].includes(word) && !script.includes(`    ${word})`)) report(`the workflow script has no ${word}`)
    const value = words[index + 1] ?? ''
    if (word === '--target') report('--target was removed; use --variant')
    if (word === '--variant' && !options.variants.some(({ id }) => id === value)) report(`no workflow variant "${value}"`)
    if (word === '--stage' && !options.stages.some(({ id }) => id === value)) report(`no workflow stage "${value}"`)
    if (word === '--action' && !options.actions.includes(value)) report(`no workflow action "${value}"`)
    if (word === '--preset') {
      const [group, preset] = value.split('=')
      const known = options.preset_groups.find(({ id }) => id === group.replace(/-/g, '_'))
      if (!known?.presets.includes(preset)) report(`no workflow preset "${value}"`)
    }
  })
}

// The reference page repeats the pins so a reader can see them in one place.
export function minimalPins(makefile, charts) {
  const pins = new Map()
  for (const name of ['CILIUM', 'ARGOCD_CHART', 'GATEWAY_API', 'AGENTGATEWAY']) {
    pins.set(name, makefile.match(new RegExp(`^${name}\\s*:?=\\s*(\\S+)`, 'm'))?.[1])
  }
  pins.set('NODE_IMAGE', makefile.match(/^NODE_IMAGE\s*\?=\s*[^:]+:([^@\s]+)/m)?.[1])
  for (const [, chart, version] of charts.matchAll(/^\s*- \{name: .*?chart: ([^,]+), version: ([^,}]+)/gm)) pins.set(chart, version)
  return pins
}

export function comparePins(page, pins, report) {
  const quoted = new Map([...page.slice(page.indexOf('## Version Pins')).matchAll(/^\| `([^`]+)` \| `([^`]+)` \|/gm)].map(match => [match[1], match[2]]))
  for (const [name, version] of pins) if (quoted.get(name) !== version) report(`${name} is pinned to ${version}; the page says ${quoted.get(name) ?? 'nothing'}`)
  for (const name of quoted.keys()) if (!pins.has(name)) report(`${name} is no longer pinned in minimal/`)
}

function checkNavigation(pages, problems) {
  const meta = readFileSync(join(site, 'app/_meta.global.tsx'), 'utf8')
  const listed = new Set(['/'])
  let section = ''
  for (const line of meta.split('\n')) {
    section = line.match(/^ {2}'?([\w-]+)'?: \{/)?.[1] ?? section
    const item = line.match(/^ {6}'?([\w-]+)'?: '/)?.[1]
    if (item) listed.add(item === 'index' ? `/${section}` : `/${section}/${item}`)
  }
  for (const route of pages.keys()) if (!listed.has(route)) problems.push(`app/_meta.global.tsx: ${route} is not in the navigation`)
  for (const route of listed) if (!pages.has(route)) problems.push(`app/_meta.global.tsx: ${route} has no page`)
}

function main() {
  const problems = []
  const pages = checkPages(repoPaths(), problems)
  checkNavigation(pages, problems)
  comparePins(
    pages.get('/reference/minimal')?.text ?? '',
    minimalPins(readFileSync(join(repo, 'minimal/Makefile'), 'utf8'), readFileSync(join(repo, 'minimal/apps/charts.yaml'), 'utf8')),
    message => problems.push(`content/reference/minimal.mdx: ${message}`)
  )
  if (problems.length) {
    console.error(problems.join('\n'))
    console.error(`\n${problems.length} stale reference(s)`)
    process.exit(1)
  }
  console.log(`repo references are current in ${pages.size} pages`)
}

// The real path, or a run through a symlinked directory would check nothing.
if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) main()
