// What the repository says about itself: the targets and variables of a Makefile,
// the stages, and the ports and host names the platform uses. Each fact is read
// from the file that decides it.
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs'
import { dirname, join, relative, resolve } from 'node:path'

const read = path => readFileSync(path, 'utf8')
const withoutComments = text => text.replace(/^\s*(#|\/\/).*$/gm, '')
const isFile = path => existsSync(path) && statSync(path).isFile()

// Names a Makefile gives the files it includes and the scripts it runs.
function makeVariables(text) {
  const values = new Map()
  for (const [, name, value] of text.matchAll(/^(?:export\s+)?([A-Z][A-Z0-9_]*)\s*[?:]?=\s*(.*)$/gm)) if (!values.has(name)) values.set(name, value.trim())
  return values
}

function expand(text, values, depth = 0) {
  if (depth > 6) return text
  return text.replace(/\$\(([A-Z][A-Z0-9_]*)\)/g, (whole, name) => (values.has(name) ? expand(values.get(name), values, depth + 1) : whole))
}

// Reads targets from a Makefile and the .mk files it includes, without running
// make: evaluating one can call Docker or need a local .env.
export function makeSurface(file, seen = new Set(), outer = new Map()) {
  const surface = { targets: new Set(), text: '', files: [] }
  if (seen.has(file) || !isFile(file)) return surface
  seen.add(file)
  const text = read(file).replace(/\\\n/g, ' ')
  const values = new Map([...outer, ...makeVariables(text)])
  surface.text += `${text}\n`
  surface.files.push(file)
  for (const line of text.split('\n')) {
    const include = line.match(/^-?include\s+(.+)$/)
    if (include) {
      for (const raw of include[1].split(/\s+/)) {
        const path = expand(raw, values).replace(/\$\((?:CURDIR|MAKEFILE_DIR)\)\/?/g, './')
        if (path.includes('$')) continue
        const child = makeSurface(resolve(dirname(file), path), seen, values)
        child.targets.forEach(target => surface.targets.add(target))
        surface.text += child.text
        surface.files.push(...child.files)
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

const scriptName = /[\w.-]+\.(?:sh|py|mjs|bats)\b/g

// Whether a Makefile, or a script it runs, reads the variable NAME. Only a use
// counts: an assignment, a comment or a word in a message does not.
export function readsVariable(name, makeText, scriptTexts) {
  const inMake = new RegExp(`\\$[({]${name}[):}]|\\$\\$\\{?${name}\\b|\\b(?:ifdef|ifndef)\\s+${name}\\b|\\b(?:origin|value|flavor)\\s+${name}\\)`)
  const inScript = new RegExp(`\\$\\{?[!#]?${name}\\b|(?:environ|env)(?:\\.get\\(|\\[|\\.)\\s*["']?${name}\\b|[gG]etenv\\(\\s*["']${name}["']|get_env\\(\\s*"${name}"|printenv\\s+${name}\\b`)
  if (inMake.test(withoutComments(makeText))) return true
  return scriptTexts.some(text => inScript.test(withoutComments(text)))
}

export function repoFacts(repo, paths) {
  const surfaces = new Map()
  const byName = new Map()
  for (const path of paths) {
    const name = path.split('/').pop()
    byName.set(name, [...(byName.get(name) ?? []), path])
  }

  const surfaceFor = dir => {
    if (!surfaces.has(dir)) surfaces.set(dir, makeSurface(join(repo, dir, 'Makefile')))
    return surfaces.get(dir)
  }

  // Every script a text names, and the scripts those name.
  const scriptsFrom = text => {
    const found = new Map()
    const queue = [text]
    while (queue.length) {
      for (const [name] of withoutComments(queue.pop()).matchAll(scriptName)) {
        for (const path of byName.get(name) ?? []) {
          if (found.has(path) || /\.bats$|(^|\/)tests?\//.test(path) || !isFile(join(repo, path))) continue
          found.set(path, read(join(repo, path)))
          queue.push(found.get(path))
        }
      }
    }
    return found
  }

  const closures = new Map()
  const makeReads = (dir, name) => {
    const surface = surfaceFor(dir)
    // make -C ../other in a recipe hands the variable on.
    if (!closures.has(dir)) {
      const called = [...surface.text.matchAll(/\$\(MAKE\)[^\n]*?-C\s+"?([^\s"]+)/g)]
        .map(([, path]) => expand(path, makeVariables(surface.text)).replace(/\$\((?:REPO_ROOT|ROOT_DIR)\)/, repo))
        .filter(path => !path.includes('$'))
        .map(path => relative(repo, resolve(repo, dir, path)))
        .filter(path => path !== dir && existsSync(join(repo, path, 'Makefile')))
      closures.set(dir, { scripts: [...scriptsFrom(surface.text).values()], called: new Set(called) })
    }
    const { scripts, called } = closures.get(dir)
    if (readsVariable(name, surface.text, scripts)) return true
    return [...called].some(path => readsVariable(name, surfaceFor(path).text, [...scriptsFrom(surfaceFor(path).text).values()]))
  }

  const stagesIn = dir =>
    new Set(existsSync(join(repo, dir, 'stages')) ? readdirSync(join(repo, dir, 'stages')).flatMap(name => name.match(/^(\d{3})-.*\.tfvars$/)?.[1] ?? []) : [])
  const clusterDirs = [...paths].filter(path => /^kubernetes\/[\w-]+\/stages$/.test(path)).map(dirname)
  const stages = new Set(clusterDirs.flatMap(dir => [...stagesIn(dir)]))
  const stageNames = new Set([...paths].flatMap(path => path.match(/^kubernetes\/[\w-]+\/stages\/(.+)\.tfvars$/)?.[1] ?? []))

  // Ports, from the settings that hold them. TEST files and prose are left out.
  const portsOf = path => {
    const text = withoutComments(read(join(repo, path)))
    const patterns = [
      /\b\w*port"?\s*[?:]?[=:]\s*"?(\d{2,5})\b/gi,
      /\b\w*PORT\w*:-(\d{2,5})\}/g,
      /^\s*-\s*"?(?:[\d.]+:)?(\d{2,5}):\d{2,5}"?\s*$/gm,
      /^\s*-\s*"?(?:[\d.]+:)?\d{2,5}:(\d{2,5})"?\s*$/gm,
      /\bEXPOSE\s+(\d{2,5})/g,
      /(?:localhost|127\.0\.0\.1|sslip\.io|\.internal|cluster\.local):(\d{2,5})\b/g,
      /variable "\w*port" \{[^}]*?default\s*=\s*(\d+)/g,
    ]
    return patterns.flatMap(pattern => [...text.matchAll(pattern)].map(([, port]) => Number(port)))
  }
  const holdsPorts = path =>
    /(^|\/)(Makefile|[\w.-]*Dockerfile|terragrunt\.hcl|kind\.yaml|services?[\w.-]*\.ya?ml|deployment[\w.-]*\.ya?ml|compose[\w.-]*\.ya?ml|all\.yaml|[\w-]+\.tfvars)$|^mk\/.*\.mk$|^terraform\/kubernetes\/[\w-]+\.tf$|^kubernetes\/scripts\/.*\.sh$|^scripts\/platform-workflow-ui\.sh$|^terraform\/kubernetes\/scripts\/sync-gitea-policies\.sh$|^minimal\/manifests\/|^minimal\/[\w-]+\.sh$/.test(path) &&
    !/(^|\/)tests?\/|^experiments\//.test(path)
  const portFiles = [...paths].filter(path => holdsPorts(path) && isFile(join(repo, path)))
  const portCache = new Map()
  const portsIn = dir => {
    if (!portCache.has(dir)) {
      portCache.set(dir, new Set(portFiles.filter(path => dir === '.' || path.startsWith(`${dir}/`)).flatMap(portsOf)))
    }
    return portCache.get(dir)
  }

  // Host names under the base domain, with the port each one answers on. The
  // Kubernetes ones are the *_public_host names the contract publishes.
  const locals = read(join(repo, 'terraform/kubernetes/locals.tf'))
  const gatewayPort = Number(read(join(repo, 'terraform/kubernetes/variables.tf')).match(/variable "gateway_https_host_port" \{[^}]*?default\s*=\s*(\d+)/)[1])
  const hosts = new Map()
  const addHost = (name, port) => hosts.set(name, (hosts.get(name) ?? new Set()).add(port))
  for (const [, name] of locals.matchAll(/^\s*\w+_public_host\s*=.*"([\w.-]+)\.\$\{local\.platform_base_domain_effective\}"$/gm)) addHost(name, gatewayPort)
  for (const [, name] of locals.matchAll(/^\s*\w+_public_host\s*=\s*"([\w.-]+)\.\$\{local\.platform_admin_base_domain_effective\}"$/gm)) addHost(name, gatewayPort)
  // Compose stacks and the workflow UI name their host and port in full.
  for (const path of portFiles.concat('Makefile')) {
    // The workflow UI's host and port are two settings, read below.
    const text = withoutComments(read(join(repo, path))).replace(/^WORKFLOW_UI_HOST.*$/m, '')
    for (const [, name, port] of text.matchAll(/([a-z][\w.-]*)\.127\.0\.0\.1\.sslip\.io(?::(\d+))?/g)) addHost(name, Number(port ?? gatewayPort))
  }
  const ui = read(join(repo, 'Makefile'))
  addHost(ui.match(/^WORKFLOW_UI_HOST \?= (.+)\.127\.0\.0\.1\.sslip\.io$/m)[1], Number(ui.match(/^WORKFLOW_UI_PORT \?= (\d+)$/m)[1]))

  return { surfaceFor, makeReads, scriptsFrom, stages, stagesIn, stageNames, clusterDirs, portsIn, hosts, gatewayPort }
}
