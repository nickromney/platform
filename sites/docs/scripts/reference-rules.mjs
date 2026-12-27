// Rules check-repo-references.mjs applies to one line, command or script at a
// time. They read no files of their own, so the tests can hand them examples.

const conflictMarker = /^(<{7}|>{7}|\|{7})( |$)|^={7}$/

export function conflictMarkers(text) {
  return text.split('\n').flatMap((line, index) => (conflictMarker.test(line) ? [index + 1] : []))
}

// Words with a slash that name something outside this repository: a host, an API
// group, a Kubernetes object, a media type.
const kubernetesKind = /^(svc|service|deploy|deployment|daemonset|ds|statefulset|sts|job|pod|configmap|secret|namespace)$/
const outside = new Set([
  'Go/HTMX',
  'actions/checkout',
  'actions/setup-node',
  'application/json',
  'kindest/node',
  'platform/policies',
  'realms/platform',
  'text/plain',
])
// Written by a run, never tracked, wherever the reader is standing.
const runOutput = /^(\.run|\.state|\.kube|tmp)\//

// Slash paths in code whose first part is not a directory at the repo root.
// Either they are relative to something the page named, or they are gone.
export function relativePathsIn(code, topLevel) {
  return code
    .split(/[\s'"`(),;|]+/)
    .map(word => word.replace(/^[A-Za-z_]+=/, '').replace(/^(\.\/)+/, '').replace(/[.:]+$/, '').replace(/\/$/, ''))
    .filter(word => /^[A-Za-z0-9_.@{*-]+(\/[A-Za-z0-9_.@{}*-]+)+$/.test(word))
    .filter(word => {
      const head = word.split('/')[0]
      if (topLevel.has(head) || outside.has(word) || runOutput.test(word) || kubernetesKind.test(head)) return false
      return !/\.\.\.|^\.\.|^\d|^\*/.test(word) && !/[^.]\.[a-z]/i.test(head)
    })
}

// Code that is only a directory (`sd-wan/`) or a script name (`audit.sh`).
export function bareNamesIn(code) {
  return code.match(/^(?:[A-Za-z0-9_.-]+\/|[A-Za-z0-9_-]+\.sh)$/)?.map(name => name.replace(/\/$/, '')) ?? []
}

// Paths written in a sentence without code marks. Without a file extension or a
// known first directory, words with slashes are usually "either/or".
export function prosePathsIn(line, topLevel) {
  const text = line
    .replace(/`[^`]*`/g, ' ')
    .replace(/\]\([^)]*\)/g, '] ')
    .replace(/<[^>]*>|https?:\/\/\S+|\w+="[^"]*"/g, ' ')
  return (text.match(/(?<![\w/.@-])[A-Za-z0-9_.-]+(?:\/[A-Za-z0-9_.-]+)+/g) ?? [])
    .map(word => word.replace(/\.$/, ''))
    .filter(word => topLevel.has(word.split('/')[0]) || /\.[a-z]{2,6}$/.test(word))
}

// A relative path is good when some path in the repo ends with it.
export function endsSomePath(path, paths) {
  const pattern = new RegExp(`(^|/)${path.replace(/[.+?^$()|[\]\\{}]/g, '\\$&').replace(/\*/g, '[^/]*')}$`)
  return [...paths].some(candidate => pattern.test(candidate))
}

// Commands from a console block are the lines with a prompt; the rest is output.
export function promptLines(fence) {
  return { ...fence, lines: fence.lines.map(line => line.match(/^\s*[$%] (.*)$/)?.[1] ?? '') }
}

// Splits a command line on operators, leaving quoted text alone.
export function simpleCommands(text) {
  const parts = ['']
  let quote = ''
  for (let index = 0; index < text.length; index += 1) {
    const char = text[index]
    if (quote) {
      if (char === quote) quote = ''
    } else if (char === '"' || char === "'") quote = char
    else if (/[|;&()]/.test(char) && text[index - 1] !== '>') {
      parts.push('')
      continue
    }
    parts[parts.length - 1] += char
  }
  return parts.map(part => part.trim()).filter(Boolean)
}

const runners = /^(bash|sh|node|python\d*|env|time|sudo|exec|uv|run|--locked|bun)$/

// The program a simple command runs and what follows it.
export function programIn(command) {
  const words = command.match(/(?:[^\s"']+|"[^"]*"|'[^']*')+/g) ?? []
  let index = 0
  while (index < words.length && (/^[A-Za-z_][A-Za-z0-9_]*=/.test(words[index]) || runners.test(words[index]))) index += 1
  return { program: (words[index] ?? '').replace(/^\.\//, ''), words: words.slice(index + 1) }
}

// The flags a script reads: the arms of its case statements, and the names it
// gives argparse or compares arguments with.
export function acceptedFlags(source) {
  const flags = new Set()
  const add = text => {
    for (const [flag] of text.matchAll(/(?<![\w-])--?[A-Za-z][\w-]*(=\*)?/g)) flags.add(flag)
  }
  for (const line of source.split('\n')) {
    if (/^\s*#/.test(line)) continue
    const arm = line.match(/^\s*\(?\s*((?:"?--?[A-Za-z][\w-]*(?:=\*|=\?\*)?"?\s*\|?\s*)+)\)/)
    if (arm) add(arm[1])
    for (const [, name] of line.matchAll(/(?:==?=?\s*|add_argument\(\s*|includes\(\s*|,\s*)["'](--?[A-Za-z][\w-]*)["']/g)) add(name)
  }
  return flags
}

export function unknownFlags(words, flags) {
  const unknown = []
  for (const word of words) {
    if (word === '--') break
    const flag = word.match(/^(--?[A-Za-z][\w-]*)(=)?/)
    if (!flag) continue
    if (!flags.has(flag[1]) && !(flag[2] && flags.has(`${flag[1]}=*`))) unknown.push(flag[1])
  }
  return unknown
}

// These scripts print a preview and stop unless they are told to go ahead.
export function previewsByDefault(source) {
  return /shell_cli_handle_standard_no_args|shell_cli_maybe_execute|SHELL_CLI_EXECUTE\}?" -ne 1/.test(source)
}

export function onlyPreviews(words) {
  return !words.some(word => /^(--execute|--dry-run|--help|-h)$/.test(word))
}

const squash = name => name.toLowerCase().replace(/[^a-z0-9]/g, '')
const bareVersion = version => version.replace(/^[A-Za-z-]*?v?(?=\d)/, '').match(/^\d+(?:\.\d+)*/)?.[0]

// What each component is pinned to, from the files that hold the pins.
export function pinnedVersions(sources) {
  const pins = new Map()
  const add = (name, version) => {
    const key = squash(name)
    const bare = bareVersion(version)
    if (key && bare?.includes('.')) pins.set(key, (pins.get(key) ?? new Set()).add(bare))
  }
  for (const text of sources) {
    for (const line of text.split('\n')) {
      if (/^\s*#/.test(line)) continue
      // registry/name:1.2.3 in an image list, a Dockerfile or a compose file.
      for (const [, name, version] of line.matchAll(/([A-Za-z0-9][\w.-]*):v?(\d+(?:\.\d+)+)/g)) add(name, version)
      // NAME_VERSION="${NAME_VERSION:-1.2.3}" and tool=v1.2.3 in the toolchain.
      const assigned = line.match(/^\s*"?([A-Za-z][\w-]*?)(?:_VERSION|_CHART)?\s*[?:]?=\s*"?(?:\$\{\w+:-)?([\w-]*?v?\d+(?:\.\d+)+)/)
      if (assigned) add(assigned[1], assigned[2])
      // The kind node image's tag is the Kubernetes version it runs.
      const node = line.match(/kindest\/node:v([\d.]+)/)
      if (node) add('kubernetes', node[1])
      const chart = line.match(/chart: ([^,]+), version: ([^,}\s]+)/)
      if (chart) add(chart[1], chart[2])
      const action = line.match(/uses:\s*([\w./-]+)@[0-9a-f]{40}\s*#\s*(v[\d.]+)/)
      if (action) add(action[1], action[2])
    }
    for (const [, name, version] of text.matchAll(/variable "(\w+?)(?:_hardened)?(?:_chart_version|_image_tag|_version)" \{[^}]*?default\s*=\s*"([^"]+)"/g)) add(name, version)
  }
  return pins
}

// Versions in a line that no pin backs. A version belongs to the nearest
// component named before it; one with no such name must still be pinned by
// something. "Bash 3.2" and other two-part numbers with no component are prose.
export function staleVersions(line, pins) {
  const everyPin = new Set([...pins.values()].flatMap(versions => [...versions]))
  const stale = []
  for (const match of line.matchAll(/(?<![\w./@:=-]|\d,)v?(\d+(?:\.\d+)+)(?![\w./]*\/\d|\.?\d)|(?<=[\w-][:=])v?(\d+(?:\.\d+)+)(?![\w./]*\/\d|\.?\d)/g)) {
    const version = match[1] ?? match[2]
    const parts = version.split('.').length
    if (parts > 3) continue
    const words = line.slice(0, match.index).split(/[^A-Za-z0-9-]+/).filter(Boolean)
    let owner
    for (let end = words.length; end > 0 && !owner; end -= 1) {
      for (const take of [3, 2, 1]) {
        const name = squash(words.slice(Math.max(0, end - take), end).join(''))
        if (pins.has(name)) {
          owner = name
          break
        }
      }
    }
    const agrees = pin => pin === version || pin.startsWith(`${version}.`)
    if (owner ? ![...pins.get(owner)].some(agrees) : parts === 3 && !everyPin.has(version)) stale.push({ version, owner })
  }
  return stale
}
