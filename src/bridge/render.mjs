// Build-time renderer driven by the Odin generator.
//
// Reads one JSON batch on stdin, writes one JSON object on stdout:
//   in  { code: [{id, lang, src}], math: [{id, tex, display}] }
//   out { code: {id: html},        math: {id: html} }
//
// Runs once per build. Everything is rendered to static HTML here so that no
// JavaScript ships to the browser.

import { createHighlighter } from 'shiki'
import katex from 'katex'

const THEME = 'ayu-dark'
const FALLBACK_LANG = 'text'

function readStdin() {
    return new Promise((resolve, reject) => {
        let buf = ''
        process.stdin.setEncoding('utf8')
        process.stdin.on('data', d => { buf += d })
        process.stdin.on('end', () => resolve(buf))
        process.stdin.on('error', reject)
    })
}

async function renderCode(items) {
    const out = {}
    if (!items.length) return out

    // Only load grammars we actually need, and only ones Shiki really has —
    // an unknown info string must degrade to plain text, not kill the build.
    const { bundledLanguages } = await import('shiki')
    // Shiki handles these itself; they are not bundled grammars.
    const SPECIAL = new Set(['text', 'txt', 'plain', 'plaintext', 'ansi'])
    const wanted = new Set()
    for (const it of items) {
        const lang = (it.lang || '').trim().toLowerCase()
        if (!lang || SPECIAL.has(lang)) continue
        if (lang in bundledLanguages) wanted.add(lang)
        else process.stderr.write(`  ! unknown language "${lang}", using ${FALLBACK_LANG}\n`)
    }

    const highlighter = await createHighlighter({
        themes: [THEME],
        langs: [...wanted]
    })

    for (const it of items) {
        const lang = (it.lang || '').trim().toLowerCase()
        const use = wanted.has(lang) ? lang : FALLBACK_LANG
        out[it.id] = highlighter.codeToHtml(it.src, {
            lang: use,
            theme: THEME,
            // Marks the language on the <pre> so CSS can label the block.
            meta: { __raw: '' },
            transformers: [{
                pre(node) {
                    node.properties['data-lang'] = use
                    return node
                }
            }]
        })
    }

    highlighter.dispose()
    return out
}

function renderMath(items) {
    const out = {}
    for (const it of items) {
        try {
            out[it.id] = katex.renderToString(it.tex, {
                displayMode: !!it.display,
                throwOnError: true,
                strict: false,
                output: 'html'
            })
        } catch (err) {
            // Don't fail the whole build for one bad formula: emit it visibly
            // broken so it is obvious in the page, and shout on stderr.
            process.stderr.write(`  ! KaTeX: ${err.message.split('\n')[0]}\n`)
            const esc = it.tex.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
            out[it.id] = `<span class="math-error" title="KaTeX error">${esc}</span>`
        }
    }
    return out
}

async function main() {
    const raw = await readStdin()
    const batch = raw.trim() ? JSON.parse(raw) : {}
    const code = Array.isArray(batch.code) ? batch.code : []
    const math = Array.isArray(batch.math) ? batch.math : []

    const result = {
        code: await renderCode(code),
        math: renderMath(math)
    }
    process.stdout.write(JSON.stringify(result))
}

main().catch(err => {
    process.stderr.write(`render.mjs failed: ${err.stack || err}\n`)
    process.exit(1)
})

