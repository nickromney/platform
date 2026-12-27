// Checks that what the pages tell a reader to run, open or edit still exists in
// this repository: Make targets and variables, script flags, repo paths, GitHub
// links to this repo, page links and anchors, workflow options, stage numbers,
// ports, host names, the navigation, and versions. Conflict markers left in a
// page are reported too. markdown_code.py finds the code in a page and
// shell-words.mjs the commands in the code.
import { existsSync, readdirSync, readFileSync, realpathSync, statSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { dirname, join, normalize, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

import { readsVariable, repoFacts } from './repo-facts.mjs'
import {
  acceptedFlags,
  bareNamesIn,
  conflictMarkers,
  endsSomePath,
  onlyPreviews,
  pinnedVersions,
  previewsByDefault,
  prosePathsIn,
  relativePathsIn,
  staleVersions,
  unknownFlags,
} from './reference-rules.mjs'
import { shellCommands } from './shell-words.mjs'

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

export function slug(heading) {
  return heading
    .trim()
    .toLowerCase()
    .replace(/[`*]/g, '')
    .replace(/[^\p{L}\p{N}\s_-]/gu, '')
    .replace(/\s/g, '-')
}

const facts = repoFacts(repo, repoPaths())

function hasTarget(surface, goal) {
  if (surface.targets.has(goal)) return true
  return [...surface.targets].some(target => {
    if (!target.includes('%')) return false
    const [before, after] = target.split('%')
    return goal.startsWith(before) && goal.endsWith(after)
  })
}

const makeOptionsWithValue = new Set(['-f', '--file', '--makefile', '-I', '--include-dir', '-o', '-W', '-j', '-l'])

// The directory, goals and variables of a make command.
export function parseMake({ words, assignments }, cwd) {
  if (!/^g?make$/.test(words[0]?.text ?? '')) return null
  let dir = cwd
  const goals = []
  const variables = assignments.map(({ text }) => text)
  for (let index = 1; index < words.length; index += 1) {
    const word = words[index].text
    const joined = word.match(/^(?:-C|--directory=)(.+)$/)
    if (joined) dir = join(dir, joined[1])
    else if (word === '-C' || word === '--directory') dir = join(dir, words[(index += 1)]?.text ?? '')
    else if (makeOptionsWithValue.has(word)) index += /^-[jl]$/.test(word) && !/^\d/.test(words[index + 1]?.text ?? '') ? 0 : 1
    else if (/^[A-Za-z_][A-Za-z0-9_]*[:?+]?=/.test(word)) variables.push(word)
    else if (!word.startsWith('-')) goals.push(word)
  }
  return { dir: normalize(dir).replace(/(.)\/$/, '$1'), goals, variables: variables.map(text => [text.split(/[:?+]?=/)[0], text.slice(text.indexOf('=') + 1)]) }
}

const isPlaceholder = text => /[<>$]|\.\.\./.test(text)

// Environment variables that a program reads for itself. No file here names them.
const readByPrograms = new Map([
  // Terragrunt's name for its --tf-path option.
  ['TG_TF_PATH', /\bterragrunt\b/],
  // How git starts ssh.
  ['GIT_SSH_COMMAND', /\bgit\b/],
])

export function checkMake(command, cwd, report) {
  const make = parseMake(command, cwd)
  if (!make || isPlaceholder(make.dir)) return
  if (!existsSync(join(repo, make.dir, 'Makefile'))) return report(`no Makefile in ${make.dir}`)
  const surface = facts.surfaceFor(make.dir)
  for (const goal of make.goals) {
    if (isPlaceholder(goal)) continue
    if (/^\d+$/.test(goal) ? !facts.stagesIn(make.dir).has(goal) : !hasTarget(surface, goal)) report(`no target "${goal}" in ${make.dir}/Makefile`)
  }
  for (const [name, value] of make.variables) {
    if (name === 'STAGE' && !isPlaceholder(value) && !facts.stages.has(value)) report(`there is no stage ${value}`)
    if (!facts.makeReads(make.dir, name) && !readByPrograms.get(name)?.test(surface.text)) report(`${make.dir}/Makefile does not read ${name}`)
  }
}

const topLevel = new Set(readdirSync(repo).filter(name => statSync(join(repo, name)).isDirectory()))
// Written while the platform runs or builds, so never tracked.
const generated = /^tools\/platform-tui\/bin$|(^|\/)(\.run|\.state|\.next|node_modules|\.terraform|\.terragrunt-cache|public\/diagrams)(\/|$)|terraform\/kubernetes\/backend\.tf$/

// These look like repo paths and are not: directories of the policies repo inside
// the cluster, a Kubernetes API group, and an MCP method name.
const notRepoPaths = new Set(['apps/v1', 'apps/apim', 'apps/mcp', 'apps/argocd-apps', 'tools/list'])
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
    execFileSync('git', ['grep', '--quiet', '--fixed-strings', '-e', pin, '--', ':!sites/docs', ':!tests', ':!*.bats'], { cwd: repo })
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

// MENTION is code quoted in a sentence, where leaving out --execute is not an
// instruction to run it that way.
export function checkScripts({ words, assignments }, cwd, paths, report, mention = false) {
  const [first, ...rest] = words.map(({ text }) => text)
  // bash x.sh runs x.sh.
  const runs = /^((ba|z|da)?sh|node|python\d*|bun|source|\.)$/.test(first ?? '')
  const program = runs ? rest.find(word => !word.startsWith('-')) : first
  const given = runs ? rest.slice(rest.indexOf(program) + 1) : rest
  if (!/\.(sh|py|mjs)$/.test(program ?? '')) return
  const path = [normalize(join(cwd, program)), program].find(candidate => paths.has(candidate) && statSync(join(repo, candidate)).isFile())
  if (!path) return
  const source = sourceOf(path, paths)
  const flags = acceptedFlags(source)
  if (/shell_cli_/.test(source)) for (const flag of ['--execute', '--dry-run', '--help', '-h']) flags.add(flag)
  for (const flag of unknownFlags(given, flags)) report(`${path} has no ${flag}`)
  if (!mention && previewsByDefault(source) && onlyPreviews(given)) report(`${path} only previews without --execute`)
  const texts = [source, ...facts.scriptsFrom(source).values()]
  for (const { text } of assignments) {
    const name = text.split('=')[0]
    if (!readsVariable(name, '', texts)) report(`${path} does not read ${name}`)
  }
}

// go, bun and npm look for their project from where they are run.
export function checkPackageTool({ words }, cwd, paths, report) {
  let [tool, ...rest] = words.map(({ text }) => text)
  if (tool === 'go' && rest[0] === '-C') {
    cwd = normalize(join(cwd, rest[1]))
    rest = rest.slice(2)
  }
  if (tool === 'go' && rest.length > 1 && /^(run|test|build|vet|generate|mod)$/.test(rest[0] ?? '')) {
    const moduleOf = start => {
      let dir = start
      while (!paths.has(join(dir, 'go.mod')) && dir !== '.') dir = dirname(dir)
      return paths.has(join(dir, 'go.mod')) ? dir : null
    }
    const home = moduleOf(cwd)
    if (home === null) return report(`go ${rest[0]} needs a go.mod, and ${cwd === '.' ? 'the repo root' : cwd} has none`)
    for (const target of rest.slice(1).filter(word => word.startsWith('./'))) {
      const path = normalize(join(cwd, target.replace(/\/?\.\.\.$/, ''))).replace(/(.)\/$/, '$1')
      if (path !== '.' && !paths.has(path)) report(`path is not in the repo: ${path}`)
      else if (moduleOf(path) !== home) report(`${path} is in another Go module than ${cwd}`)
    }
  }
  if (/^(npm|bun)$/.test(tool) && rest[0] === 'run' && rest[1] && !/[./<$]/.test(rest[1])) {
    const file = join(repo, cwd, 'package.json')
    if (!existsSync(file) || !JSON.parse(readFileSync(file, 'utf8')).scripts?.[rest[1]]) report(`no package script "${rest[1]}" in ${cwd}`)
  }
}

// The files that decide which version of something runs here.
function readPins(paths) {
  const holders = /(^|\/)(Dockerfile|[\w.-]+\.Dockerfile|compose[\w.-]*\.ya?ml|preload-images\.txt|hardened\.txt|toolchain-versions\.sh|mise\.toml)$|^terraform\/kubernetes\/variables\.tf$|^minimal\/(Makefile|apps\/charts\.yaml)$|^\.github\/workflows\/|^kubernetes\/kind\/targets\/kind\.tfvars$/
  return pinnedVersions([...paths].filter(path => holders.test(path) && !path.startsWith('experiments/') && statSync(join(repo, path)).isFile()).map(path => readFileSync(join(repo, path), 'utf8')))
}

// What markdown_code.py finds in each page.
function parsePages(files) {
  const output = execFileSync('uv', ['run', '--locked', '--project', repo, 'python', join(site, 'scripts/markdown_code.py'), ...files], {
    encoding: 'utf8',
    maxBuffer: 64 * 1024 * 1024,
  })
  return new Map(Object.entries(JSON.parse(output)))
}

// Stage numbers, whether in a sentence, a list or a command.
export function stagesNamedIn(text) {
  const named = []
  for (const [, list] of text.matchAll(/\bstages?[\s`*]+(?:(?:from|between|number)[\s`*]+)?((?:\d{3,4}(?:-[a-z][\w-]*)?(?!\d)(?:[`*+,/]|\s|–|-|(?:and|or|to|through|then)\b)*)+)/gi)) named.push(...list.matchAll(/\d{3,4}(?:-[a-z][\w-]*)?/g))
  for (const match of text.matchAll(/\bSTAGE=(\d+)\b|--stage[ =](\d[\w-]*)/g)) named.push([match[1] ?? match[2]])
  return [...new Set(named.map(([name]) => name))]
}

// Variables that point outside the repository, so a path under one is not ours.
const outsideVariables = new Set(['HOME', 'TMPDIR'])

// A path written with a variable or .. in front, as the path in the repo it means.
export function repoPathOf(word, cwd) {
  const variable = word.match(/^\$\{?(\w+)\}?\/(.+)$/)
  if (variable) return outsideVariables.has(variable[1]) ? null : variable[2]
  return /^\.\.\//.test(word) ? normalize(join(cwd, word)).replace(/(.)\/$/, '$1') : null
}

const localHost = String.raw`(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\]|host\.docker\.internal|host\.lima\.internal|<address>)`

// Ports a line tells the reader to use on this machine.
export function portsNamedIn(text) {
  const named = []
  for (const pattern of [
    new RegExp(`(?<![\\w.])${localHost}:(\\d{2,5})(?![\\d:])`, 'g'),
    /\bports?[\s`:]+(?:number[\s`]+)?(\d{2,5})\b/gi,
    /--port[ =](\d{2,5})\b/g,
    /(?:^|[\s`(]):(\d{2,5})\b/g,
    /\bPORT=(\d{2,5})\b/g,
  ]) {
    named.push(...[...text.matchAll(pattern)].map(([, port]) => Number(port)))
  }
  // HOST:CONTAINER in docker run, LOCAL:REMOTE in a port-forward.
  const mapped = [...text.matchAll(/(?:-p\s+|--publish[ =]|port-forward\b.*?\s)(?:[\d.]+:)?(\d{2,5}):(\d{2,5})\b/g)]
  return { named, chosen: mapped.map(match => Number(match[1])), mapped: mapped.map(match => Number(match[2])) }
}

// Names under the base domain, with the port of the URL they are in.
export function hostsNamedIn(text) {
  return [...text.matchAll(/([A-Za-z0-9*<>][\w.*<>-]*)\.127\.0\.0\.1\.sslip\.io(?::(\d+))?/g)].map(([, name, port]) => ({ name, port: Number(port ?? 0) }))
}

// The cluster a line is about: the one that its heading names, or else the
// heading above that.
export function clusterOf(headings, line) {
  let level = 7
  for (const heading of headings.filter(({ line: at }) => at <= line).reverse()) {
    if (heading.level >= level) continue
    level = heading.level
    const named = new Set(heading.text.match(/\b(Kind|Lima)\b/g))
    if (named.size === 1) return `kubernetes/${[...named][0].toLowerCase()}`
  }
  return null
}

const makefileDirs = paths => [...paths].filter(path => /\/Makefile$/.test(path)).map(path => dirname(path))

// Review environments make a host for each branch, and *.admin is the wildcard
// of the gateway's certificate.
const hostPatterns = /^(\*|<service>-<branch>)\.review$|^\*\.(admin|dev|uat)$/

// A stage that is gone, and the page that says so.
const removedStages = new Map([['950-local-idp', '/operations/guided-workflows']])

// Languages that hold data. Their commands are not looked for, because a key or
// a string is not one; paths, stages, ports, hosts and make commands still are.
const dataLanguages = /^(hcl|tf|terraform|yaml|yml|json|jsonc|toml|ini|go|ts|tsx|js|mjs|jsx|python|py|sql|dockerfile|diff|mermaid|d2|html|css|make|makefile)$/

function checkPages(paths, problems) {
  const pins = readPins(paths)
  const checkRelative = (code, cwd, say) => {
    for (const path of relativePathsIn(code, topLevel)) {
      if (generated.test(path) || readerCreates.test(path)) continue
      if (!expandBraces(path).every(option => paths.has(normalize(join(cwd, option))) || endsSomePath(option, paths))) say(`path is not in the repo: ${path}`)
    }
  }
  const files = walk(contentRoot).filter(file => file.endsWith('.mdx'))
  const parsed = parsePages(files)
  const pages = new Map()
  for (const file of files) {
    const text = readFileSync(file, 'utf8')
    const route = `/${relative(contentRoot, file).replace(/\.mdx$/, '').replace(/(^|\/)index$/, '')}`.replace(/(.)\/$/, '$1')
    pages.set(route, { file, text, ...parsed.get(file), anchors: new Set(parsed.get(file).headings.map(({ text: heading }) => slug(heading))) })
  }

  for (const [route, { file, text, directives, blocks, codes, headings, prose }] of pages) {
    const name = relative(repo, file)
    const report = number => message => {
      const problem = `${name}:${number}: ${message}`
      if (!problems.includes(problem)) problems.push(problem)
    }
    // Where the page tells the reader to stand, if that is not the repo root.
    const home = directives.directory ?? '.'
    if (home !== '.' && !paths.has(home)) report(1)(`directory is not in the repo: ${home}`)

    const commandsOf = code => shellCommands(code.text, code.line)
    const makeDirs = new Set(
      [...blocks, ...codes].flatMap(commandsOf).flatMap(command => parseMake(command, home)?.dir ?? []).filter(dir => dir !== '.' && existsSync(join(repo, dir, 'Makefile')))
    )
    if (route.startsWith('/apps/') && existsSync(join(repo, route.slice(1)))) makeDirs.add(route.slice(1))

    for (const number of conflictMarkers(text)) report(number)('conflict marker')

    // An app's page uses that app's ports. Any other page may name any port the
    // platform sets.
    const appDirs = [...makeDirs].filter(dir => dir.startsWith('apps/'))
    const ownPorts = route.startsWith('/apps/') && appDirs.length ? [...appDirs, 'terraform/kubernetes'].map(facts.portsIn) : [facts.portsIn('.')]
    const chosen = new Set(portsNamedIn(text).chosen)
    for (const [, port] of text.matchAll(/\bWORKFLOW_UI_PORT=(\d+)/g)) chosen.add(Number(port))
    const knownPort = port => chosen.has(port) || ownPorts.some(ports => ports.has(port))

    text.split('\n').forEach((line, index) => {
      const say = report(index + 1)
      for (const { version, owner } of staleVersions(line, pins)) {
        say(owner ? `${owner} is not pinned to ${version} here; it is ${[...pins.get(owner)].join(' or ')}` : `nothing here is pinned to ${version}`)
      }
      for (const stage of stagesNamedIn(line)) if (!facts.stages.has(stage) && !facts.stageNames.has(stage) && removedStages.get(stage) !== route) say(`there is no stage ${stage}`)
      const ports = portsNamedIn(line)
      for (const port of [...ports.named, ...ports.mapped]) if (!knownPort(port)) say(`nothing this page describes uses port ${port}`)
      for (const { name: host, port } of hostsNamedIn(line)) {
        const known = facts.hosts.get(host)
        if (!known && !hostPatterns.test(host) && !readerCreates.test(host)) say(`the platform has no host ${host}`)
        else if (known && port && !known.has(port) && !chosen.has(port)) say(`${host} does not answer on port ${port}`)
      }
      for (const [address] of line.matchAll(/\b[a-z][\w-]*\.[a-z][\w-]*\.svc(?:\.cluster\.local)?(?::\d+)?/g)) {
        if (!readerCreates.test(address) && !serviceExists(address)) say(`nothing in the repo uses ${address}`)
      }
    })

    prose.forEach(({ line: number, text: line }) => {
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
    })

    // make -C DIR TARGET, wherever it stands: in prose without code marks, in a
    // comment, in an attribute of a component. What follows the target is not read.
    text.split('\n').forEach((line, index) => {
      for (const [, dir, target] of line.matchAll(/\bmake -C ([\w./-]*\w)(?: ([A-Za-z][\w-]*\w)(?![\w=/]))?(?=[^\w/]|$)/g)) {
        // Without a Makefile it is a path from another directory, or a placeholder.
        // The commands are read in order below, and know which.
        if (target && existsSync(join(repo, dir, 'Makefile')) && !hasTarget(facts.surfaceFor(dir), target)) report(index + 1)(`no target "${target}" in ${dir}/Makefile`)
      }
    })

    // A variable the page names or exports, without the command that reads it.
    const checkVariable = (word, line, say) => {
      // Lower case is a label or a setting of some other program.
      const variable = word.match(/^\$?([A-Z][A-Z0-9]*_[A-Z0-9_]*[A-Z0-9])(=.*)?$/s)?.[1]
      if (!variable || outsideVariables.has(variable) || readByPrograms.has(variable)) return
      // Under a heading about one cluster, that cluster's Makefile has to read
      // it. Elsewhere, one that the page uses does.
      const cluster = clusterOf(headings, line)
      const dirs = cluster ? [cluster] : [...makeDirs, ...makefileDirs(paths).filter(dir => text.includes(`${dir}/Makefile`)), '.']
      if (dirs.some(dir => facts.makeReads(dir, variable))) return
      const other = makefileDirs(paths).find(dir => facts.makeReads(dir, variable))
      if (other && (cluster || makeDirs.size)) say(`${variable} is read by ${other}/Makefile, not by ${cluster ? `${cluster}/Makefile` : 'one this page uses'}`)
      else if (!other && !readSomewhere(variable, paths)) say(`nothing reads ${variable}`)
    }

    for (const { text: code, line } of codes) {
      const say = report(line)
      for (const command of commandsOf({ text: code, line })) {
        checkMake(command, home, say)
        checkScripts(command, home, paths, say, true)
        checkPackageTool(command, home, paths, say)
        checkWorkflowCommand(command, workflowOptions, workflowScript, say)
        const quoted = command.words.length === 1 ? command.words : command.words.length ? [] : command.assignments
        for (const { text: word } of quoted) checkVariable(word, line, say)
      }
      for (const pin of quotedPins(code)) if (!usedInRepo(pin)) say(`nothing in the repo uses ${pin}`)
      if (isPlaceholder(code)) continue
      for (const path of repoPathsIn(code)) if (!pathExists(path, paths)) say(`path is not in the repo: ${path}`)
      checkRelative(code, home, say)
      for (const bare of bareNamesIn(code)) {
        if (!generated.test(bare) && !readerCreates.test(bare) && !endsSomePath(bare, paths)) say(`nothing in the repo is named ${bare}`)
      }
    }

    for (const block of blocks) {
      const data = dataLanguages.test(block.language)
      for (const [index, line] of block.text.split('\n').entries()) {
        for (const pin of quotedPins(line)) if (!usedInRepo(pin)) report(block.line + index)(`nothing in the repo uses ${pin}`)
      }
      let cwd = home
      let cloned = false
      const pushed = []
      let last = home
      const before = []
      for (const command of commandsOf(block)) {
        const say = report(command.line)
        while (before.length > command.depth) cwd = before.pop()
        while (before.length < command.depth) before.push(cwd)
        const [program, target] = command.words.map(({ text: word }) => word)
        if (data && program !== 'make') continue
        if (program === 'git' && target === 'clone' && command.words.some(({ text: word }) => /\/platform(\.git)?$/.test(word))) cloned = true
        if (program === 'popd' || (program === 'cd' && target === '-')) {
          cwd = program === 'popd' ? pushed.pop() ?? null : last
          continue
        }
        if (/^(cd|pushd)$/.test(program) && target) {
          last = cwd
          if (program === 'pushd') pushed.push(cwd)
          const inRepo = repoPathOf(target, cwd ?? home)
          cwd = cloned && target === 'platform' ? '.' : /show-toplevel/.test(command.words[1].raw) ? '.' : inRepo ?? (/^[~/$<]|\$\(/.test(target) ? null : normalize(join(cwd ?? '.', target)))
          cwd = !cwd || cwd.startsWith('..') ? null : cwd.replace(/(.)\/$/, '$1')
          if (cwd && cwd !== '.' && !pathExists(cwd, paths)) say(`directory is not in the repo: ${cwd}`)
          continue
        }
        checkWorkflowCommand(command, workflowOptions, workflowScript, say)
        if (program === 'export') for (const { text: word } of command.words.slice(1)) checkVariable(word, command.line, say)
        for (const { text: word } of command.words) {
          if (/jsonpath/.test(word) && /\\\\/.test(word)) say('a doubled backslash in a jsonpath matches nothing')
          const path = cwd === null ? null : repoPathOf(word, cwd)
          if (path && path !== '.' && !generated.test(path) && !paths.has(path) && !endsSomePath(path, paths)) say(`path is not in the repo: ${word}`)
        }
        if (cwd === null) continue
        checkMake(command, cwd, say)
        // A text block can be a diagram of what calls what.
        checkScripts(command, cwd, paths, say, block.language === 'text')
        checkPackageTool(command, cwd, paths, say)
        for (const { text: word } of command.words) {
          if (isPlaceholder(word)) continue
          checkRelative(word, cwd, say)
          for (const path of repoPathsIn(word)) {
            // A path may be relative to where the block has changed to.
            if (!pathExists(path, paths) && !pathExists(normalize(join(cwd, path)), paths)) say(`path is not in the repo: ${path}`)
          }
          if (/^\.\/[\w./-]+$/.test(word) && !/\.\.\./.test(word) && !pathExists(normalize(join(cwd, word)).replace(/\/$/, ''), paths)) say(`path is not in the repo: ${normalize(join(cwd, word))}`)
        }
      }
      if (data) for (const [index, line] of block.text.split('\n').entries()) {
        if (isPlaceholder(line)) continue
        // A manifest may name a path in the policies repo, which copies this one.
        for (const path of repoPathsIn(line)) if (!pathExists(path, paths) && !endsSomePath(path, paths)) report(block.line + index)(`path is not in the repo: ${path}`)
      }
    }
  }
  return pages
}

// Whether any script, Makefile or program outside the docs reads the variable.
const readers = new Map()
function readSomewhere(name, paths) {
  if (!readers.has(name)) {
    const files = [...paths].filter(path => /(\.(sh|mk|py|mjs|hcl|go)|(^|\/)Makefile)$/.test(path) && !path.startsWith('sites/docs/') && !/(^|\/)tests?\//.test(path) && statSync(join(repo, path)).isFile())
    readers.set(name, files.some(path => {
      const text = readFileSync(join(repo, path), 'utf8')
      return text.includes(name) && readsVariable(name, /(\.mk|Makefile)$/.test(path) ? text : '', [text])
    }))
  }
  return readers.get(name)
}

// A Service address is right when the repo writes it, or defines a Service of
// that name in that namespace.
function serviceExists(address) {
  const [host, port] = address.split(':')
  const [service, namespace] = host.split('.')
  return usedInRepo(`${service}.${namespace}.svc${host.endsWith('.local') ? '.cluster.local' : ''}${port ? `:${port}` : ''}`)
}

const workflowOptions = JSON.parse(readFileSync(join(repo, 'kubernetes/workflow/options.json'), 'utf8'))
const workflowScript = readFileSync(join(repo, 'scripts/platform-workflow.sh'), 'utf8')

export function checkWorkflowCommand({ words: tokens }, options, script, report) {
  const words = tokens.map(({ text }) => text)
  const at = words.findIndex(word => word.endsWith('scripts/platform-workflow.sh'))
  if (at < 0) return
  words.slice(at + 1).forEach((word, index, rest) => {
    const [flag, joined] = word.startsWith('--') ? word.split(/=(.*)/) : []
    if (!flag || rest[index + 1]?.includes('$')) return
    if (!['--execute', '--dry-run', '--help'].includes(flag) && !script.includes(`    ${flag})`)) report(`the workflow script has no ${flag}`)
    const value = joined ?? rest[index + 1] ?? ''
    if (flag === '--target') report('--target was removed; use --variant')
    if (flag === '--variant' && !options.variants.some(({ id }) => id === value)) report(`no workflow variant "${value}"`)
    if (flag === '--stage' && !options.stages.some(({ id }) => id === value)) report(`no workflow stage "${value}"`)
    if (flag === '--action' && !options.actions.includes(value)) report(`no workflow action "${value}"`)
    if (flag === '--preset') {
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
