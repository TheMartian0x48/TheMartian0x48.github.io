# themartian0x48.github.io

A static blog built by a generator written in Odin, against cmark-gfm.
Code is syntax-highlighted and math is typeset **at build time**, so the
published pages load no JavaScript for either.

The only script on the site is ~1KB inline, for the light/dark toggle: one line
in `<head>` that applies a stored choice before first paint, and a click handler
at the end of `<body>`. Without JavaScript the toggle stays hidden and the site
stays light.

## Writing

Posts are markdown files in `content/posts/`. The filename can carry the date:

```
content/posts/2026-12-24-rebuilding-this-site-in-odin.md
```

```markdown
---
title: Rebuilding this site with a static site generator in Odin
date: 2026-12-24          # optional if the filename starts with YYYY-MM-DD-
slug: custom-slug         # optional; defaults to the filename
series: odin-internals    # optional; must match a file in content/series/
part: 1                   # optional; orders the post within its series
tags: odin, cmark      # optional; each must be listed in content/tags.txt
summary: One line, used for the meta description.
draft: false
---

Body starts here.
```

Series live in `content/series/<slug>.md` with `title`, `status` and `summary`.
Site-wide settings are in `content/site.conf`. `content/about.md` is the about page.

### Tags

`content/tags.txt` is the tag vocabulary: one tag per line, lowercase letters,
digits and hyphens. A post's `tags:` must match an entry **exactly** — anything
else fails the build rather than creating a tag.

That is the whole mechanism for keeping one tag from existing under two
spellings, and it works because nothing is ever normalised automatically. The
canonical spelling is the one you write in `tags.txt`, so:

- `mathCalculus` cannot be registered at all — the charset rule rejects it.
- Listing both `mathcalculus` and `math-calculus` is refused as a collision.
- A post using `Odin` fails with `did you mean "odin"?` and is left untouched.

Adding a tag is therefore a two-step edit: add the line, then use it. A tag in
the list that no post uses is fine — it simply gets no page. Each tag in use
gets `/tags/<tag>/`, including tags with a single post, and `/tags/` indexes
them.

Supported: everything in GitHub Flavored Markdown — tables, footnotes,
strikethrough, task lists, autolinks — plus `$inline$` and `$$display$$` math.

## Building

```sh
make              # publish-ready: skips drafts
make drafts       # include drafts, for previewing
make serve        # serve the repo root on http://127.0.0.1:8321
make drafts serve # both, for previewing drafts in the browser
```

`serve` does not build — restarting a server should not recompile the
generator — so compose the two when you want fresh output.

`make help` lists every target.

Output is written to the repo root and committed; GitHub Pages serves it
directly. `git add -A && git push` publishes.

The palette is [Everforest](https://github.com/sainnhe/everforest) (hard). The
toggle flips between exactly two states, light and dark, and persists the choice
in `localStorage`; light is the default. Code blocks stay Ayu Dark in both.

`content/posts/kitchen-sink.md` is a permanent draft that exercises every
feature in one page. Build with `make drafts` and open `/blog/kitchen-sink/` after
touching the rendering pipeline.

## Requirements

```sh
brew install odin cmark-gfm
```

The Node side of the build is installed on first `make`; `make deps` does it
up front, and `make -B deps` forces a reinstall.

## How it works

```
content/*.md
   │
   ├─ frontmatter.odin   flat `key: value` frontmatter
   ├─ cmark/             cmark-gfm bindings
   ├─ transform.odin     walks the AST, collects code blocks and math
   │                     ── collection only; nothing is mutated yet
   ├─ bridge.odin  ──►   node src/bridge/render.mjs   (one process per build)
   │                       Shiki  → ayu-dark HTML
   │                       KaTeX  → renderToString
   │                     results cached in .cache/render.json by content hash
   ├─ transform.odin     splices the HTML back into the AST
   ├─ render.odin        builds pages from src/templates/*.html
   └─ repo root          index.html, blog/, series/, tags/, sitemap.xml
```

Two details worth knowing before changing anything:

**`vendor:commonmark` cannot be used here.** cmark-gfm's render signature takes
a third `cmark_llist *extensions` argument that plain cmark's does not, and its
node type enum tags each type with a two-bit class in the high bits
(`CMARK_NODE_TYPE_BLOCK` is `0x8000`). The vendored bindings get both wrong
against libcmark-gfm. `src/gen/cmark/cmark_gfm.odin` declares its own.

**Math is scanned on the AST, never on the markdown source.** A fenced block is
a `Code_Block` node and backticked text is a `Code` node; neither is a `Text`
node, and the math scanner only visits `Text` nodes. That is why `$not math$`
inside a code fence cannot be typeset — those bytes are never looked at.

## npm versions are pinned deliberately

The corporate Nexus mirror quarantines recent releases. Shiki 4.8.2 and
`@ungap/structured-clone` 1.4.1 both return HTTP 403 through it, so
`src/bridge/package.json` pins exact versions and overrides the latter. Check
that a tarball is actually served before bumping either.
