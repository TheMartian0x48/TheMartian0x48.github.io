package main

import cm "./cmark"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

// Static site generator for TheMartian0x48.github.io.
//
//   odin build src/gen -out:.build/gen -extra-linker-flags:"-L/opt/homebrew/lib"
//   .build/gen [--drafts] [--out <dir>]
//
// Markdown is parsed by cmark-gfm. Code blocks and math are rendered to static
// HTML by a single Node subprocess (Shiki + KaTeX), so the published pages load
// no JavaScript at all.

HOME_POST_LIMIT :: 8

// Options are shared by the parse and the render so the extension list and the
// footnote handling match. .Unsafe is required for the raw-HTML nodes we splice
// in; it is safe here because every byte of content is authored in this repo.
MARKDOWN_OPTIONS :: cm.Options{.Footnotes, .Smart, .Unsafe}

Args :: struct {
	out_dir: string,
	drafts:  bool,
}

parse_args :: proc() -> Args {
	a := Args {
		out_dir = ".",
	}
	argv := os.args[1:]
	for i := 0; i < len(argv); i += 1 {
		switch argv[i] {
		case "--drafts":
			a.drafts = true
		case "--out":
			if i + 1 < len(argv) {
				i += 1
				a.out_dir = strings.trim_right(argv[i], "/")
				if a.out_dir == "" {a.out_dir = "."}
			}
		case "-h", "--help":
			fmt.println("usage: gen [--drafts] [--out <dir>]")
			os.exit(0)
		case:
			fmt.eprintfln("unknown argument %q", argv[i])
			os.exit(2)
		}
	}
	return a
}

main :: proc() {
	started := time.now()
	args := parse_args()
	log_start(args.out_dir, args.drafts)

	site: Site
	site_load_config(&site)
	load_series(&site)
	if !load_tags(&site) {
		log_fatal("tag vocabulary is invalid")
	}
	load_posts(&site, args.drafts)
	load_about(&site)
	link_series(&site)
	// Fatal, unlike an unknown series: a tag that is not in the vocabulary has
	// no canonical spelling, and guessing one is how a tag ends up duplicated.
	if !link_tags(&site) {
		log_fatal("unknown or repeated tags")
	}

	log_phase(
		"content",
		"%d post%s, %d series, %d tag%s",
		len(site.posts),
		len(site.posts) == 1 ? "" : "s",
		len(site.series),
		len(site.tags),
		len(site.tags) == 1 ? "" : "s",
	)

	r: Renderer
	renderer_init(&r)

	// --- phase 1: parse everything, register code and math, mutate nothing ---
	// The documents are all held open at once because render_html needs each
	// parser alive for its extension list.
	post_docs := make([]cm.Document, len(site.posts))
	post_trans := make([]Transform, len(site.posts))
	for i in 0 ..< len(site.posts) {
		post_docs[i] = cm.parse(site.posts[i].body_md, MARKDOWN_OPTIONS)
		post_trans[i] = transform_collect(&r, &post_docs[i])
	}

	series_docs := make([]cm.Document, len(site.series))
	series_trans := make([]Transform, len(site.series))
	for i in 0 ..< len(site.series) {
		series_docs[i] = cm.parse(site.series[i].body_md, MARKDOWN_OPTIONS)
		series_trans[i] = transform_collect(&r, &series_docs[i])
	}

	about_doc := cm.parse(site.about_md, MARKDOWN_OPTIONS)
	about_trans := transform_collect(&r, &about_doc)

	log_phase("markdown", "parsed %d document(s)", len(site.posts) + len(site.series) + 1)

	// --- phase 2: one Node subprocess for the whole site ---
	if !renderer_flush(&r) {
		log_fatal("rendering code/math failed")
	}
	log_phase(
		"highlight",
		"%d block(s): %d cached, %d rendered%s",
		r.hits + r.misses,
		r.hits,
		r.misses,
		r.spawned ? " via node" : "",
	)

	// --- phase 3: splice results in and render to HTML ---
	for i in 0 ..< len(site.posts) {
		transform_apply(&r, &post_trans[i])
		site.posts[i].body_html = cm.to_html(&post_docs[i], MARKDOWN_OPTIONS)
	}
	for i in 0 ..< len(site.series) {
		transform_apply(&r, &series_trans[i])
		site.series[i].body_html = cm.to_html(&series_docs[i], MARKDOWN_OPTIONS)
	}
	transform_apply(&r, &about_trans)
	site.about_html = cm.to_html(&about_doc, MARKDOWN_OPTIONS)

	// --- phase 4: write pages ---
	templates, tok := templates_load()
	if !tok {
		log_fatal("could not load templates")
	}

	// Wipe the generated directories first. Without this, a page whose slug
	// changed — or a post switched to `draft: true` — would linger in the
	// output tree and get committed as a stale, unreachable page.
	clean_output(args.out_dir)

	written := 0
	emit :: proc(out_dir, rel, html: string, written: ^int) {
		if write_page(out_dir, rel, html) {
			written^ += 1
		}
	}

	emit(args.out_dir, "index.html", render_index(&site, templates), &written)
	emit(args.out_dir, "about/index.html", render_about(&site, templates), &written)
	emit(args.out_dir, "blog/index.html", render_blog_list(&site, templates), &written)
	emit(args.out_dir, "series/index.html", render_series_index(&site, templates), &written)
	emit(args.out_dir, "tags/index.html", render_tags_index(&site, templates), &written)

	for i in 0 ..< len(site.posts) {
		rel := fmt.tprintf("blog/%s/index.html", site.posts[i].slug)
		emit(args.out_dir, rel, render_post(&site, templates, i), &written)
	}
	for i in 0 ..< len(site.series) {
		rel := fmt.tprintf("series/%s/index.html", site.series[i].slug)
		emit(args.out_dir, rel, render_series_page(&site, templates, i), &written)
	}
	// A tag with one post still gets a page, by choice. A tag with none is
	// registered but unused — no page, and nothing links to it.
	for i in 0 ..< len(site.tags) {
		if len(site.tags[i].post_idx) == 0 {continue}
		rel := fmt.tprintf("tags/%s/index.html", site.tags[i].slug)
		emit(args.out_dir, rel, render_tag_page(&site, templates, i), &written)
	}

	// Stylesheets are authored in src/styles and copied into static/css, so
	// `make` is the only command needed to see a change.
	written += copy_assets(args.out_dir)

	emit(args.out_dir, "sitemap.xml", render_sitemap(&site), &written)

	// Keeps GitHub Pages from running its Jekyll pass over the repo.
	emit(args.out_dir, ".nojekyll", "", &written)

	log_phase("pages", "%d file(s) written", written)

	// --- cleanup ---
	for i in 0 ..< len(site.posts) {transform_destroy(&post_trans[i]); cm.destroy(&post_docs[i])}
	for i in 0 ..< len(site.series) {transform_destroy(&series_trans[i]); cm.destroy(&series_docs[i])}
	transform_destroy(&about_trans)
	cm.destroy(&about_doc)

	log_done(started, written, args.out_dir, r.hits, r.misses)
}

// Directories whose contents are entirely generated, so they are safe to
// remove wholesale. Everything else the build writes is overwritten in place.
GENERATED_DIRS :: []string{"blog", "series", "tags", "about"}

clean_output :: proc(out_dir: string) {
	for dir in GENERATED_DIRS {
		path := fmt.tprintf("%s/%s", out_dir, dir)
		if !os.is_directory(path) {
			continue
		}
		if err := os.remove_all(path); err != nil {
			log_warn("could not clear %s: %v", path, err)
		}
	}
}

// Hand-written assets that live under src/ but must be served from static/.
ASSETS :: []struct {
	from, to: string,
}{{"src/styles/main.css", "static/css/main.css"}}

copy_assets :: proc(out_dir: string) -> (n: int) {
	for a in ASSETS {
		data, err := os.read_entire_file_from_path(a.from, context.temp_allocator)
		if err != nil {
			log_warn("cannot read asset %s: %v", a.from, err)
			continue
		}
		if write_page(out_dir, a.to, string(data)) {
			n += 1
		}
	}
	return
}
