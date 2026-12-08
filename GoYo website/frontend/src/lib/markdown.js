// A small Markdown reader for CREDITS.md, the one page whose text lives in a
// file the owner edits by hand. It knows only what that file uses: #/##/###
// headings, paragraphs, "-" lists, pipe tables, **bold** and [text](url)
// links. HTML comments are notes for whoever edits the file and are dropped.
//
// It builds React elements and never sets raw HTML, so anything else in the
// file, markup included, shows as plain text. Links open only for http(s)
// and mailto; any other link shows as its text.
import { createElement as h } from 'react'

const HEADING = /^(#{1,3})\s+(.*?)\s*#*\s*$/
const LIST_ITEM = /^\s*[-*]\s+(.*)$/
const TABLE_ROW = /^\s*\|/
const TABLE_RULE = /^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?\s*$/
// A link's url may hold one level of brackets: Wikimedia Commons file names
// often do, as in File:Smoo_Cave_(2019).jpg.
const INLINE = /\*\*(.+?)\*\*|\[([^\]]+)\]\(((?:[^()\s]|\([^()\s]*\))+)\)/g

/** The url if it is a web or mail link, else null. */
export function safeHref(url) {
  return /^(https?:\/\/|mailto:)/i.test(url) ? url : null
}

// "| a | b \| c |" -> ['a', 'b | c']: unescaped pipes split cells.
function cells(line) {
  const inner = line.trim().replace(/^\|/, '').replace(/(?<!\\)\|$/, '')
  return inner.split(/(?<!\\)\|/).map((cell) => cell.trim().replace(/\\\|/g, '|'))
}

/** The file as a list of blocks: heading, paragraph, list or table. */
export function parseMarkdown(source) {
  const lines = source.replace(/<!--[\s\S]*?-->/g, '').split(/\r?\n/)
  const blocks = []
  let i = 0
  while (i < lines.length) {
    const line = lines[i]
    if (!line.trim()) {
      i += 1
      continue
    }
    const heading = line.match(HEADING)
    if (heading) {
      blocks.push({ type: 'heading', level: heading[1].length, text: heading[2] })
      i += 1
      continue
    }
    if (LIST_ITEM.test(line)) {
      const items = []
      while (i < lines.length && lines[i].trim()) {
        const item = lines[i].match(LIST_ITEM)
        if (item) items.push(item[1].trim())
        else if (/^\s/.test(lines[i])) items[items.length - 1] += ' ' + lines[i].trim()
        else break
        i += 1
      }
      blocks.push({ type: 'list', items })
      continue
    }
    if (TABLE_ROW.test(line) && i + 1 < lines.length && TABLE_RULE.test(lines[i + 1])) {
      const header = cells(line)
      const rows = []
      i += 2
      while (i < lines.length && TABLE_ROW.test(lines[i])) {
        rows.push(cells(lines[i]))
        i += 1
      }
      blocks.push({ type: 'table', header, rows })
      continue
    }
    const text = []
    while (
      i < lines.length &&
      lines[i].trim() &&
      !HEADING.test(lines[i]) &&
      !LIST_ITEM.test(lines[i]) &&
      !(TABLE_ROW.test(lines[i]) && i + 1 < lines.length && TABLE_RULE.test(lines[i + 1]))
    ) {
      text.push(lines[i].trim())
      i += 1
    }
    blocks.push({ type: 'paragraph', text: text.join(' ') })
  }
  return blocks
}

/** One line of text as tokens: text, strong (with children) and link. */
export function parseInline(text) {
  const tokens = []
  let last = 0
  for (const match of text.matchAll(INLINE)) {
    if (match.index > last) tokens.push({ type: 'text', text: text.slice(last, match.index) })
    if (match[1] !== undefined) tokens.push({ type: 'strong', children: parseInline(match[1]) })
    else tokens.push({ type: 'link', href: match[3], text: match[2] })
    last = match.index + match[0].length
  }
  if (last < text.length) tokens.push({ type: 'text', text: text.slice(last) })
  return tokens
}

function renderTokens(tokens) {
  return tokens.map((token, i) => {
    if (token.type === 'strong') return h('strong', { key: i }, renderTokens(token.children))
    if (token.type === 'link') {
      const href = safeHref(token.href)
      if (!href) return token.text
      const external = !href.toLowerCase().startsWith('mailto:')
      return h(
        'a',
        external ? { key: i, href, target: '_blank', rel: 'noreferrer' } : { key: i, href },
        token.text,
      )
    }
    return token.text
  })
}

/** A line of the file's text, with its bold and links. */
export function Inline({ text }) {
  return renderTokens(parseInline(text))
}

/** One block of the file. `id` anchors a heading for the page's contents. */
export function MarkdownBlock({ block, id }) {
  switch (block.type) {
    case 'heading':
      return h(`h${block.level}`, { id }, h(Inline, { text: block.text }))
    case 'list':
      return h(
        'ul',
        null,
        block.items.map((item, i) => h('li', { key: i }, h(Inline, { text: item }))),
      )
    case 'table':
      return h(
        'div',
        { className: 'doc-table' },
        h(
          'table',
          null,
          h(
            'thead',
            null,
            h('tr', null, block.header.map((cell, i) => h('th', { key: i, scope: 'col' }, h(Inline, { text: cell })))),
          ),
          h(
            'tbody',
            null,
            block.rows.map((row, r) =>
              h('tr', { key: r }, row.map((cell, c) => h('td', { key: c }, h(Inline, { text: cell })))),
            ),
          ),
        ),
      )
    case 'paragraph':
    default:
      return h('p', null, h(Inline, { text: block.text }))
  }
}

/**
 * A page made from the blocks: the first # heading is its title (`fallback`
 * if there is none), the blocks before the first ## are its lead, and the
 * rest, from that ## on, is its body.
 */
export function pageParts(blocks, fallback) {
  const titleAt = blocks.findIndex((b) => b.type === 'heading' && b.level === 1)
  const title = titleAt >= 0 ? blocks[titleAt].text : fallback
  const rest = blocks.filter((_, i) => i !== titleAt)
  const firstSection = rest.findIndex((b) => b.type === 'heading' && b.level === 2)
  if (firstSection < 0) return { title, lead: [], body: rest }
  return { title, lead: rest.slice(0, firstSection), body: rest.slice(firstSection) }
}
