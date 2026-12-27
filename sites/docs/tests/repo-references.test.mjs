import assert from 'node:assert/strict'
import { describe, test } from 'node:test'

import {
  checkMake,
  checkPackageTool,
  checkScripts,
  checkWorkflowCommand,
  clusterOf,
  comparePins,
  expandBraces,
  hostsNamedIn,
  minimalPins,
  parseMake,
  portsNamedIn,
  quotedPins,
  repoPathOf,
  repoPathsIn,
  stagesNamedIn,
} from '../scripts/check-repo-references.mjs'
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
} from '../scripts/reference-rules.mjs'
import { shellCommands } from '../scripts/shell-words.mjs'

const command = text => shellCommands(text)[0]
const words = text => shellCommands(text).map(found => found.words.map(word => word.text).join(' '))

const collect = run => {
  const problems = []
  run(message => problems.push(message))
  return problems
}

describe('repo reference checks', () => {
  test('a Make target that does not exist is reported', () => {
    assert.deepEqual(collect(report => checkMake(command('make -C minimal up'), '.', report)), [])
    assert.deepEqual(collect(report => checkMake(command('make -C minimal help'), '.', report)), ['no target "help" in minimal/Makefile'])
    assert.equal(collect(report => checkMake(command('make -C sd-wan/lima up'), '.', report)).length, 1)
  })

  test('removed workflow flags, stages, and presets are reported', () => {
    const options = {
      variants: [{ id: 'kind' }],
      stages: [{ id: '900' }],
      actions: ['plan'],
      preset_groups: [{ id: 'resource_profile', presets: ['minimal'] }],
    }
    const script = ['variant', 'target', 'stage', 'action', 'preset'].map(name => `    --${name})`).join('\n')
    const check = flags =>
      collect(report => checkWorkflowCommand(command(`scripts/platform-workflow.sh preview --execute ${flags}`), options, script, report))
    assert.deepEqual(check('--variant kind --stage 900 --action plan --preset resource-profile=minimal'), [])
    assert.equal(check('--target kind').length, 1)
    assert.equal(check('--stage 950-local-idp').length, 1)
    assert.equal(check('--preset resource-profile=huge').length, 1)
    assert.equal(check('--gone').length, 1)
  })

  test('a pin the page misquotes, omits, or still lists is reported', () => {
    const pins = minimalPins(
      'NODE_IMAGE ?= kindest/node:v1.2.3@sha256:abc\nCILIUM := 1.0.0\nARGOCD_CHART := 2.0.0\nGATEWAY_API := v3\nAGENTGATEWAY := v4\n',
      '          - {name: dex, namespace: sso, repo: "x", chart: dex, version: 0.1.0, hold: "why"}\n'
    )
    assert.equal(pins.get('NODE_IMAGE'), 'v1.2.3')
    assert.equal(pins.get('dex'), '0.1.0')
    const row = (name, version) => `| \`${name}\` | \`${version}\` | |`
    const rows = [...pins].map(([name, version]) => row(name, version))
    const page = lines => `## Version Pins\n\n${lines.join('\n')}\n`
    assert.deepEqual(collect(report => comparePins(page(rows), pins, report)), [])
    assert.equal(collect(report => comparePins(page([...rows.slice(1), row('CILIUM', '9')]), pins, report)).length, 1)
    assert.equal(collect(report => comparePins(page(rows.slice(1)), pins, report)).length, 1)
    assert.equal(collect(report => comparePins(page([...rows, row('gone', '1')]), pins, report)).length, 1)
  })

  test('image tags and commit SHAs are picked out of code', () => {
    const sha = 'a'.repeat(40)
    assert.deepEqual(quotedPins(`docker pull dhi.io/dex:1.2.3-debian13 # ${sha}`), ['dhi.io/dex:1.2.3-debian13', sha])
    assert.deepEqual(quotedPins('docker login dhi.io'), [])
  })

  test('paths are found and braces expanded', () => {
    assert.deepEqual(repoPathsIn('edit ./minimal/kind.yaml, then docs'), ['minimal/kind.yaml'])
    assert.deepEqual(expandBraces('kubernetes/{kind,lima}/Makefile'), ['kubernetes/kind/Makefile', 'kubernetes/lima/Makefile'])
  })

  test('conflict markers are reported by line, and a rule in a table is not', () => {
    assert.deepEqual(conflictMarkers('a\n<<<<<<< HEAD\nb\n=======\nc\n>>>>>>> main\n'), [2, 4, 6])
    assert.deepEqual(conflictMarkers('| --- | --- |\n========\n'), [])
  })

  test('a path under a removed directory is picked out, and names from elsewhere are not', () => {
    const top = new Set(['kubernetes'])
    assert.deepEqual(relativePathsIn('bash sd-wan/lima/up.sh kubernetes/kind/Makefile', top), ['sd-wan/lima/up.sh'])
    assert.deepEqual(relativePathsIn('docker pull quay.io/a/b; kubectl get svc/x; cat .run/kind/y', top), [])
    assert.deepEqual(prosePathsIn('See sd-wan/lima/README.md or kubernetes/gone and init/plan/apply.', top), [
      'sd-wan/lima/README.md',
      'kubernetes/gone',
    ])
    assert.deepEqual(prosePathsIn('A [link](../a/b.md) and `code/c.sh` and https://x.test/d/e.html', top), [])
    assert.deepEqual(bareNamesIn('sd-wan/'), ['sd-wan'])
    assert.deepEqual(bareNamesIn('gone.sh'), ['gone.sh'])
    assert.equal(endsSomePath('cilium/dev', new Set(['policies/cilium/dev'])), true)
    assert.equal(endsSomePath('ilium/dev', new Set(['policies/cilium/dev'])), false)
  })

  test('flags come from the argument handling, not from comments or usage text', () => {
    const flags = acceptedFlags('# --old)\nusage: --shown\ncase "$1" in\n  -o|--output)\n  --since=*)\n  "--quoted")\n')
    assert.deepEqual([...flags].sort(), ['--output', '--quoted', '--since=*', '-o'])
    assert.deepEqual(unknownFlags(['--output', 'x', '--since=5m', '--gone', '--', '--later'], flags), ['--gone'])
  })

  test('commands are found however the shell text wraps them', () => {
    for (const text of [
      'make up',
      'eval "make up"',
      'f() { make up; }',
      'function f { make up; }',
      'user@host ~ % make up',
      'user@host:~/platform$ make up',
      '➜  platform git:(main) ✗ make up',
      'PS C:\\\\platform> make up',
      '$ make up',
      '% make up',
      'sudo -u me make up',
      'time make up',
      'A=1 env -u B nice -n 10 make up',
      'if true; then make up; fi',
      'while :; do make up; done',
      'cd x && make up',
      'echo "$(make up)"',
      'echo `make up`',
      "bash -c 'make up'",
      '(make up)',
      'make \\\n  up',
      'make up # not this',
      'make up >out 2>&1',
      'find . -name x -exec make up \\;',
    ]) {
      assert.ok(words(text).includes('make up'), text)
    }
    assert.deepEqual(words("a --x 'b | c' | d; e"), ['a --x b | c', 'd', 'e'])
    assert.deepEqual(words('cat <<EOF\nmake gone\nEOF\nmake up'), ['cat', 'make up'])
    assert.deepEqual(words("it doesn't matter\nmake up"), ['it doesn t matter', 'make up'])
    const [, inner, after] = shellCommands('cd a\n(cd b)\nmake up')
    assert.deepEqual([inner.depth, inner.line, after.depth, after.line], [1, 2, 0, 3])
  })

  test('a variable is checked against the Makefile the command uses', () => {
    const check = text => collect(report => checkMake(command(text), '.', report))
    assert.deepEqual(check('make -C kubernetes/kind 900 apply KIND_IMAGE_DISTRIBUTION_MODE=load'), [])
    assert.deepEqual(check('make -C kubernetes/lima 900 apply KIND_IMAGE_DISTRIBUTION_MODE=load'), [
      'kubernetes/lima/Makefile does not read KIND_IMAGE_DISTRIBUTION_MODE',
    ])
    assert.deepEqual(check('TG_TF_PATH=terraform make -C kubernetes/kind 900 plan'), [])
    assert.deepEqual(check('TG_GONE=1 make -C kubernetes/kind 900 plan'), ['kubernetes/kind/Makefile does not read TG_GONE'])
    assert.deepEqual(check('make -C kubernetes/kind apply STAGE=950'), ['there is no stage 950'])
    assert.deepEqual(check('make -C kubernetes/kind 950 apply'), ['no target "950" in kubernetes/kind/Makefile'])
    assert.equal(parseMake(command('make --directory=minimal up'), '.').dir, 'minimal')
  })

  test('go runs from its own module, and package scripts from their own package', () => {
    const paths = new Set(['tools/platform-tui/go.mod', 'tools/platform-tui/cmd/platform-tui'])
    const check = (text, cwd) => collect(report => checkPackageTool(command(text), cwd, paths, report))
    assert.equal(check('go run ./tools/platform-tui/cmd/platform-tui', '.').length, 1)
    assert.deepEqual(check('go run ./cmd/platform-tui', 'tools/platform-tui'), [])
    assert.equal(check('bun run media:d2', '.').length, 1)
    assert.deepEqual(check('bun run media:d2', 'sites/docs'), [])
  })

  test('a line is about the cluster its heading names', () => {
    const headings = [[1, 1, 'Lima Walkthrough'], [5, 2, 'Kind'], [8, 3, 'Modes'], [12, 2, 'Kind and Lima'], [20, 2, 'Reset']]
      .map(([line, level, text]) => ({ line, level, text }))
    const about = line => clusterOf(headings, line)
    assert.deepEqual([2, 6, 9, 13, 21].map(about), ['kubernetes/lima', 'kubernetes/kind', 'kubernetes/kind', 'kubernetes/lima', 'kubernetes/lima'])
    assert.equal(clusterOf([{ line: 1, level: 1, text: 'Makefiles' }], 3), null)
  })

  test('stages, ports, hosts and paths behind a variable are picked out', () => {
    assert.deepEqual(stagesNamedIn('Stages `600` and `950`, then --stage 800 or STAGE=901'), ['600', '950', '800', '901'])
    assert.deepEqual(stagesNamedIn('It took 950 seconds'), [])
    assert.deepEqual(new Set(portsNamedIn('http://localhost:8003, port `8443`, --port 8765').named), new Set([8003, 8443, 8765]))
    assert.deepEqual(portsNamedIn('docker run -p 127.0.0.1:8090:8080 x').mapped, [8080])
    assert.deepEqual(hostsNamedIn('https://argocd.admin.127.0.0.1.sslip.io:8443/x'), [{ name: 'argocd.admin', port: 8443 }])
    assert.equal(repoPathOf('$REPO_ROOT/scripts/gone.sh', '.'), 'scripts/gone.sh')
    assert.equal(repoPathOf('$HOME/x', '.'), null)
    assert.equal(repoPathOf('../..', 'tools/platform-tui'), '.')
  })

  test('an unknown flag or a command that only previews is reported against the real script', () => {
    const paths = new Set(['scripts/audit-docker-builds.sh', 'scripts/lib/shell-cli.sh'])
    const check = (text, mention) =>
      collect(report => checkScripts(command(text), '.', paths, report, mention))
    assert.deepEqual(check('scripts/audit-docker-builds.sh --execute subnetcalc-go'), [])
    assert.deepEqual(check('scripts/audit-docker-builds.sh --execute --gone'), ['scripts/audit-docker-builds.sh has no --gone'])
    assert.deepEqual(check('scripts/audit-docker-builds.sh'), ['scripts/audit-docker-builds.sh only previews without --execute'])
    assert.deepEqual(check('scripts/audit-docker-builds.sh', true), [])
    assert.equal(previewsByDefault('shell_cli_handle_standard_no_args usage'), true)
    assert.equal(onlyPreviews(['--dry-run']), false)
  })

  test('a version must match the pin of the component it is written beside', () => {
    const pins = pinnedVersions(['CILIUM ?= 1.20.6\nimage: dhi.io/argocd:3.6.7-debian13\nNODE_IMAGE ?= kindest/node:v1.37.0@sha256:a\n'])
    const stale = line => staleVersions(line, pins).map(({ version }) => version)
    assert.deepEqual(stale('Argo CD 3.6.7 with Cilium v1.20 on Kubernetes 1.37'), [])
    assert.deepEqual(stale('Argo CD 3.6.1 with Cilium 3.6.7'), ['3.6.1', '3.6.7'])
    assert.deepEqual(stale('It is 9.9.9 now'), ['9.9.9'])
    assert.deepEqual(stale('Bash 3.2, 127.0.0.1 and 10.0.0.0/8'), [])
  })
})
