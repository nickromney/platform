// Splits shell text into the commands a reader would run. It reads quotes,
// comments, continued lines, here-documents, subshells, and the commands inside
// $(...), backticks and bash -c. It expands nothing: a word that holds a variable
// says so.

const keywords = new Set(['if', 'then', 'elif', 'else', 'fi', 'for', 'while', 'until', 'do', 'done', 'case', 'esac', '{', '}', '!'])

// Commands that run the command after them, with their options that take a value.
const wrappers = new Map([
  ['sudo', ['-u', '-g', '-C', '-h', '-p', '--user', '--group']],
  ['time', ['-f', '-o']],
  ['env', ['-u', '-C', '-S', '--unset', '--chdir']],
  ['command', []],
  ['exec', ['-a']],
  ['eval', []],
  ['nohup', []],
  ['nice', ['-n', '--adjustment']],
  ['timeout', ['-s', '-k', '--signal', '--kill-after']],
  ['xargs', ['-I', '-n', '-P', '-L', '-d']],
  ['watch', ['-n', '--interval']],
  ['caffeinate', ['-t', '-w']],
  ['uv run', ['--project', '--directory', '--with', '--python', '-p', '--group', '--extra']],
])

export const isAssignment = word => /^[A-Za-z_][A-Za-z0-9_]*\+?=/.test(word)

// One prompt in front of a command, as terminals and man pages print it.
const withoutPrompt = line => line
  .replace(/^(\s*)(?:\S+@\S+(?: \S+)? ?[$%#]|PS [^>]*>|➜ {2}\S+(?: git:\(\S*\))?(?: ✗)?)\s+(?=\S)/, '$1')
  .replace(/^(\s*)(?:\([\w.-]+\)\s*)?[$%❯➜>]\s+(?=\S)/, '$1')

// The end of a $(...) or `...` that starts at INDEX, and the text inside it.
function substitution(text, index) {
  if (text[index] === '`') {
    const end = text.indexOf('`', index + 1)
    return end < 0 ? null : { end, inner: text.slice(index + 1, end) }
  }
  let depth = 0
  let quote = ''
  for (let at = index; at < text.length; at += 1) {
    const char = text[at]
    if (char === '\\') at += 1
    else if (quote) quote = char === quote ? '' : quote
    else if (char === "'" || char === '"') quote = char
    else if (char === '(') depth += 1
    else if (char === ')' && (depth -= 1) === 0) return { end: at, inner: text.slice(text.indexOf('(', index) + 1, at) }
  }
  return null
}

function tokens(text) {
  const found = []
  const heredocs = []
  let line = 0
  let word = null
  const start = () => (word ??= { text: '', raw: '', line, nested: [], quoted: false })
  const finish = () => {
    if (word) found.push({ type: 'word', ...word })
    word = null
  }
  for (let index = 0; index < text.length; index += 1) {
    const char = text[index]
    const next = text[index + 1]
    if (char === '\\' && next === '\n') {
      line += 1
      index += 1
    } else if (char === '\\' && next !== undefined) {
      start().text += next
      word.raw += char + next
      index += 1
    } else if ((char === '$' && next === '(' && text[index + 2] !== '(') || char === '`' || (/[<>]/.test(char) && next === '(')) {
      const inside = substitution(text, index)
      if (!inside) return null
      start().nested.push({ text: inside.inner, line })
      word.text += '$()'
      word.raw += text.slice(index, inside.end + 1)
      line += text.slice(index, inside.end).split('\n').length - 1
      index = inside.end
    } else if (char === "'") {
      const end = text.indexOf("'", index + 1)
      if (end < 0) return null
      start().text += text.slice(index + 1, end).replace(/\$/g, '\0')
      word.quoted = true
      word.raw += text.slice(index, end + 1)
      line += text.slice(index, end).split('\n').length - 1
      index = end
    } else if (char === '"') {
      start().quoted = true
      word.raw += char
      for (index += 1; text[index] !== '"'; index += 1) {
        if (index >= text.length) return null
        if (text[index] === '\n') line += 1
        if (text[index] === '\\' && /["\\$`\n]/.test(text[index + 1] ?? '')) {
          word.raw += text[index]
          index += 1
        } else if ((text[index] === '$' && text[index + 1] === '(') || text[index] === '`') {
          const inside = substitution(text, index)
          if (!inside) return null
          word.nested.push({ text: inside.inner, line })
          word.text += '$()'
          word.raw += text.slice(index, inside.end + 1)
          index = inside.end
          continue
        }
        word.text += text[index]
        word.raw += text[index]
      }
      word.raw += '"'
    } else if (char === '#' && !word) {
      while (index + 1 < text.length && text[index + 1] !== '\n') index += 1
    } else if (char === '\n') {
      finish()
      found.push({ type: 'end', line })
      line += 1
      // The body of a here-document is data.
      while (heredocs.length) {
        const { tag, strip } = heredocs.shift()
        for (;;) {
          const end = text.indexOf('\n', index + 1)
          const body = text.slice(index + 1, end < 0 ? text.length : end)
          index = end < 0 ? text.length : end
          line += 1
          if ((strip ? body.trim() : body) === tag || end < 0) break
        }
      }
    } else if (/\s/.test(char)) finish()
    else if (char === '<' && next === '<' && text[index + 2] !== '<') {
      finish()
      const heredoc = text.slice(index).match(/^<<(-?)\s*(["']?)([\w.-]+)\2/)
      if (!heredoc) return null
      heredocs.push({ tag: heredoc[3], strip: heredoc[1] === '-' })
      index += heredoc[0].length - 1
    } else if (/[<>]/.test(char)) {
      // <name> is a placeholder in the docs, not a redirection.
      const placeholder = text.slice(index).match(/^<[A-Za-z][\w -]*>/)
      if (placeholder) {
        start().text += placeholder[0]
        word.raw += placeholder[0]
        index += placeholder[0].length - 1
        continue
      }
      if (word && /^\d$/.test(word.text)) word = null
      finish()
      const operator = text.slice(index).match(/^(?:<<<|>>|>\||[<>]&?)/)[0]
      found.push({ type: 'redirect', line })
      index += operator.length - 1
    } else if (char === '(' && word) {
      start().text += char
      word.raw += char
    } else if (char === ')' && word?.text.includes('(')) {
      word.text += char
      word.raw += char
    } else if (/[;&|()]/.test(char)) {
      finish()
      found.push({ type: char === '(' ? 'open' : char === ')' ? 'close' : 'end', line })
    } else {
      start().text += char
      word.raw += char
    }
  }
  finish()
  return found
}

// Takes the keywords, assignments and wrappers off the front of a command.
function commandFrom(words) {
  const assignments = []
  let rest = [...words]
  // f() { ... or function f { ...
  if (/^[\w.-]+\(\)$/.test(rest[0]?.text ?? '')) rest.shift()
  else if (rest[0]?.text === 'function') rest.splice(0, 2)
  for (;;) {
    const [first, second] = rest
    if (!first) break
    if (!first.quoted && keywords.has(first.text)) rest.shift()
    else if (isAssignment(first.raw)) assignments.push(rest.shift())
    else {
      const name = first.text === 'uv' && second?.text === 'run' ? 'uv run' : first.text
      const valued = wrappers.get(name)
      if (!valued) break
      rest = rest.slice(name === 'uv run' ? 2 : 1)
      while (rest[0]?.text.startsWith('-')) {
        const option = rest.shift().text
        if (valued.includes(option)) rest.shift()
        if (option === '--') break
      }
      if (name === 'timeout') rest.shift()
      if (rest.length === 0) return { assignments, words: words.slice(words.indexOf(first)) }
    }
  }
  return { assignments, words: rest }
}

// The commands in TEXT in order, as { words, assignments, line, depth }. DEPTH
// counts subshells, so a cd in one can be forgotten after it.
export function shellCommands(source, firstLine = 1, depth = 0) {
  const text = source.split('\n').map(withoutPrompt).join('\n')
  const parsed = tokens(text)
  // Output with a lone apostrophe in it. Read each line for itself.
  if (!parsed) {
    const lines = text.split('\n')
    if (lines.length === 1) return shellCommands(text.replace(/['"`]|\$\(|<</g, ' '), firstLine, depth)
    return lines.flatMap((line, index) => shellCommands(line, firstLine + index, depth))
  }
  const commands = []
  let words = []
  let level = depth
  let redirected = false
  const finish = () => {
    if (words.length) {
      const command = { ...commandFrom(words), line: firstLine + words[0].line, depth: level }
      commands.push(command)
      for (const word of words) for (const { text: inner, line } of word.nested) commands.push(...shellCommands(inner, firstLine + line, level + 1))
      const [program, ...given] = command.words
      const script = /^(ba|z|da)?sh$/.test(program?.text ?? '') && given[given.findIndex(({ text: word }) => /^-[a-z]*c$/.test(word)) + 1]
      if (script && given.some(({ text: word }) => /^-[a-z]*c$/.test(word))) {
        commands.push(...shellCommands(script.text.replace(/\0/g, '$'), firstLine + script.line, level + 1))
      }
      if (words[0].text === 'eval') commands.push(...shellCommands(words.slice(1).map(word => word.text.replace(/\0/g, '$')).join(' '), firstLine + words[0].line, level + 1))
      const run = program?.text === 'find' ? given.findIndex(({ text: word }) => /^-(exec|ok)(dir)?$/.test(word)) : -1
      if (run >= 0) commands.push({ ...commandFrom(given.slice(run + 1).filter(({ text: word }) => !/^[;+]$/.test(word))), line: command.line, depth: level + 1 })
    }
    words = []
  }
  for (const token of parsed) {
    if (token.type === 'redirect') redirected = true
    else if (token.type === 'word') {
      if (!redirected) words.push(token)
      redirected = false
    } else {
      finish()
      redirected = false
      if (token.type === 'open') level += 1
      if (token.type === 'close') level = Math.max(depth, level - 1)
    }
  }
  finish()
  return commands
}
