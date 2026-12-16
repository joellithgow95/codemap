// Pure (no DOM, no network): renders markdown source as HTML with line-level change marks, for the
// file panel's READ tab. The source is untrusted repo text, so nothing is passed through raw: every
// character is escaped first and only the tags built here are emitted. No raw HTML, no images, and
// only http(s) links (opened with rel="noopener noreferrer").

const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;')

export const isMarkdownPath = (path) => /\.(md|markdown|mdx)$/i.test(path)

// A unified-diff patch -> which new-side lines were added, and which removed lines sat before which
// new-side line. Removed text is keyed by the new line that follows it (lineCount + 1 = at the end).
export function parsePatch(patch) {
  const added = new Set()
  const removed = new Map()
  if (!patch) return { added, removed, any: false }
  let n = 0
  let pending = []
  const flush = () => {
    if (pending.length) removed.set(n, [...(removed.get(n) ?? []), ...pending])
    pending = []
  }
  for (const l of patch.split('\n')) {
    const h = /^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@/.exec(l)
    if (h) {
      flush()
      n = Number(h[1])
    } else if (l.startsWith('+')) {
      flush()
      added.add(n++)
    } else if (l.startsWith('-')) pending.push(l.slice(1))
    else if (l.startsWith(' ')) {
      flush()
      n++
    }
  }
  flush()
  return { added, removed, any: added.size > 0 || removed.size > 0 }
}

// Inline spans. Escape first, then rewrite the escaped text; code spans are lifted out so their
// contents are not styled.
export function inline(src) {
  const codes = []
  let s = esc(src).replace(/`([^`]+)`/g, (_, c) => `\u0000${codes.push(`<code>${c}</code>`) - 1}\u0000`)
  s = s
    .replace(/!\[([^\]]*)\]\([^)]*\)/g, '<span class="md-img">[image: $1]</span>')
    .replace(/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/g, '<a href="$2" target="_blank" rel="noopener noreferrer">$1</a>')
    .replace(/\*\*([^*]+)\*\*|__([^_]+)__/g, (_, a, b) => `<strong>${a ?? b}</strong>`)
    .replace(/(^|[^*\w])\*([^*\s][^*]*)\*(?!\*)/g, '$1<em>$2</em>')
    .replace(/(^|[^_\w])_([^_\s][^_]*)_(?![_\w])/g, '$1<em>$2</em>')
    .replace(/~~([^~]+)~~/g, '<s>$1</s>')
  // eslint-disable-next-line no-control-regex
  return s.replace(/\u0000(\d+)\u0000/g, (_, i) => codes[Number(i)])
}

// Source -> blocks, each remembering its 1-based source lines [from, to] so changes can be mapped.
export function parseBlocks(text, firstLine = 1) {
  const lines = text.split('\n')
  const blocks = []
  let i = 0
  if (firstLine === 1 && lines[0]?.trim() === '---') {
    const end = lines.findIndex((l, j) => j > 0 && l.trim() === '---')
    if (end > 0) {
      blocks.push({ type: 'meta', from: 1, to: end + 1, lines: lines.slice(1, end) })
      i = end + 1
    }
  }
  const at = (j) => j + firstLine
  while (i < lines.length) {
    const line = lines[i]
    let m
    if (!line.trim()) {
      i++
    } else if ((m = /^(`{3,}|~{3,})\s*([\w+-]*)/.exec(line))) {
      let j = i + 1
      while (j < lines.length && !lines[j].startsWith(m[1])) j++
      blocks.push({ type: 'code', lang: m[2], from: at(i), to: at(Math.min(j, lines.length - 1)), lines: lines.slice(i + 1, j), first: at(i + 1) })
      i = j + 1
    } else if ((m = /^(#{1,6})\s+(.*?)\s*#*\s*$/.exec(line))) {
      blocks.push({ type: 'h', level: m[1].length, text: m[2], from: at(i), to: at(i) })
      i++
    } else if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(line)) {
      blocks.push({ type: 'hr', from: at(i), to: at(i) })
      i++
    } else if (/^\s*>/.test(line)) {
      let j = i
      while (j < lines.length && /^\s*>/.test(lines[j])) j++
      blocks.push({ type: 'quote', from: at(i), to: at(j - 1), lines: lines.slice(i, j).map((l) => l.replace(/^\s*> ?/, '')) })
      i = j
    } else if (/^\s*\|.*\|\s*$/.test(line)) {
      let j = i
      while (j < lines.length && /^\s*\|.*\|\s*$/.test(lines[j])) j++
      blocks.push({ type: 'table', from: at(i), to: at(j - 1), lines: lines.slice(i, j) })
      i = j
    } else if ((m = /^(\s*)([-*+]|\d+[.)])\s+(\[[ xX]\]\s+)?(.*)$/.exec(line))) {
      // One block per item, with its indented continuation lines.
      let j = i + 1
      while (j < lines.length && lines[j].trim() && !/^\s*([-*+]|\d+[.)])\s+/.test(lines[j]) && /^\s+\S/.test(lines[j])) j++
      const task = m[3] ? m[3].trim().toLowerCase() === '[x]' : null
      blocks.push({
        type: 'li',
        depth: Math.floor(m[1].replace(/\t/g, '  ').length / 2),
        ordered: /\d/.test(m[2]),
        mark: m[2],
        task,
        from: at(i),
        to: at(j - 1),
        lines: [m[4], ...lines.slice(i + 1, j).map((l) => l.trim())],
      })
      i = j
    } else {
      let j = i + 1
      while (j < lines.length && lines[j].trim() && !/^(#{1,6}\s|`{3}|~{3}|\s*>|\s*\|.*\|\s*$|\s*([-*+]|\d+[.)])\s+)/.test(lines[j])) j++
      blocks.push({ type: 'p', from: at(i), to: at(j - 1), lines: lines.slice(i, j) })
      i = j
    }
  }
  return blocks
}

const slug = (s) => s.toLowerCase().replace(/[^\w]+/g, '-')

// Each source line of a block is wrapped in <span class="ins"> when added, so a one-line edit inside
// a long paragraph is visible without lighting up the whole paragraph.
function lineSpan(html, from, k, marks) {
  return marks.added.has(from + k) ? `<span class="ins">${html}</span>` : html
}

function blockHtml(b, marks) {
  const touched = (() => {
    for (let n = b.from; n <= b.to; n++) if (marks.added.has(n)) return true
    return false
  })()
  const allNew = (() => {
    for (let n = b.from; n <= b.to; n++) if (!marks.added.has(n)) return false
    return true
  })()
  const cls = touched ? (allNew ? 'chg new' : 'chg') : ''
  const body = (() => {
    switch (b.type) {
      case 'h':
        return `<h${b.level} class="md-h" data-level="${b.level}" id="md-${esc(slug(b.text))}"><span class="fold">▾</span>${inline(b.text)}</h${b.level}>`
      case 'hr':
        return '<hr>'
      case 'meta':
        return `<pre class="md-meta">${esc(b.lines.join('\n'))}</pre>`
      case 'code':
        return `<pre class="md-code">${b.lines.map((l, k) => lineSpan(esc(l) || ' ', b.first, k, marks)).join('\n')}</pre>`
      case 'quote':
        return `<blockquote>${b.lines.map((l, k) => lineSpan(inline(l), b.from, k, marks)).join('<br>')}</blockquote>`
      case 'table': {
        const rows = b.lines.map((l, k) => ({ cells: l.trim().replace(/^\||\|$/g, '').split('|').map((c) => c.trim()), n: b.from + k }))
        const rule = rows.length > 1 && rows[1].cells.every((c) => /^:?-{2,}:?$/.test(c))
        const out = rows.filter((_, k) => !(rule && k === 1)).map((r, k) => {
          const tag = rule && k === 0 ? 'th' : 'td'
          return `<tr${marks.added.has(r.n) ? ' class="ins"' : ''}>${r.cells.map((c) => `<${tag}>${inline(c)}</${tag}>`).join('')}</tr>`
        })
        return `<div class="md-tablewrap"><table>${out.join('')}</table></div>`
      }
      case 'li': {
        const box = b.task === null ? `<span class="mk">${b.ordered ? esc(b.mark) : '•'}</span>` : `<span class="mk task ${b.task ? 'done' : ''}">${b.task ? '☑' : '☐'}</span>`
        return `<div class="md-li" style="--d:${Math.min(b.depth, 6)}">${box}<span class="tx">${b.lines.map((l, k) => lineSpan(inline(l), b.from, k, marks)).join(' ')}</span></div>`
      }
      default:
        return `<p>${b.lines.map((l, k) => lineSpan(inline(l), b.from, k, marks)).join(' ')}</p>`
    }
  })()
  return `<div class="md-b ${cls}" data-t="${b.type}"${b.type === 'h' ? ` data-level="${b.level}"` : ''}>${body}</div>`
}

// Removed text is rendered as markdown too, wrapped as one struck-through block per hunk.
function removedHtml(lines) {
  const inner = parseBlocks(lines.join('\n'), 1)
    .map((b) => blockHtml(b, { added: new Set(), removed: new Map() }))
    .join('')
  return `<div class="md-b gone" data-t="gone">${inner || `<p>${esc(lines.join(' '))}</p>`}</div>`
}

// -> { html, changes } where changes counts the blocks marked added or removed.
export function renderMarkdown(text, patch) {
  const marks = parsePatch(patch)
  const blocks = parseBlocks(text)
  const total = text.split('\n').length
  const out = []
  let changes = 0
  const removedKeys = [...marks.removed.keys()].sort((a, b) => a - b)
  let r = 0
  const emitRemoved = (upTo) => {
    while (r < removedKeys.length && removedKeys[r] <= upTo) {
      out.push(removedHtml(marks.removed.get(removedKeys[r])))
      changes++
      r++
    }
  }
  for (const b of blocks) {
    emitRemoved(b.from)
    const html = blockHtml(b, marks)
    if (html.includes('md-b chg')) changes++
    out.push(html)
  }
  emitRemoved(total + 1)
  return { html: out.join(''), changes, hadPatch: marks.any }
}
