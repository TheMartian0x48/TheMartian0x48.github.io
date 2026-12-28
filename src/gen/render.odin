package main

import "core:fmt"
import "core:strings"

// Builds the HTML fragments and pages. Lists are assembled here rather than in
// the templates so there is no need for a template language with loops.

NAV :: []struct {
	label, href, key: string,
} {
	{"home", "/", "home"},
	{"blog", "/blog/", "blog"},
	{"tags", "/tags/", "tags"},
	{"about", "/about/", "about"},
}

nav_html :: proc(active: string) -> string {
	b := strings.builder_make()
	for item in NAV {
		cur := item.key == active ? ` aria-current="page"` : ""
		fmt.sbprintf(&b, `<a href="%s"%s>%s</a>`, item.href, cur, item.label)
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

// The SERIES block: a two-up grid of slug + post count.
series_html :: proc(s: ^Site) -> string {
	if len(s.series) == 0 {
		return ""
	}
	b := strings.builder_make()
	strings.write_string(&b, "<section>\n<h2>series</h2>\n<ul class=\"series\">\n")
	for ser in s.series {
		n := len(ser.post_idx)
		fmt.sbprintf(
			&b,
			"<li><a href=\"%s\"><span class=\"name\">%s</span><span class=\"n\">%d post%s</span></a></li>\n",
			ser.url,
			esc(ser.slug, context.temp_allocator),
			n,
			n == 1 ? "" : "s",
		)
	}
	strings.write_string(&b, "</ul>\n</section>\n")
	return strings.to_string(b)
}

// A run of post rows: date, title, and an optional [series] tag.
post_rows_html :: proc(s: ^Site, indices: []int, show_tags := true) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "<ul class=\"posts\">\n")
	for i in indices {
		p := s.posts[i]
		iso := date_iso(p.date, context.temp_allocator)
		short := date_short(p.date, context.temp_allocator)

		tag := ""
		if show_tags && p.series != "" {
			tag = fmt.tprintf(
				"<span class=\"tag\">%s</span>",
				esc(p.series, context.temp_allocator),
			)
		}
		draft := p.draft ? "<span class=\"tag draft\">draft</span>" : ""

		fmt.sbprintf(
			&b,
			"<li><a href=\"%s\"><time datetime=\"%s\">%s</time>" +
			"<span class=\"t\">%s%s%s</span></a></li>\n",
			p.url,
			iso,
			iso,
			esc(p.title, context.temp_allocator),
			tag,
			draft,
		)
		_ = short
	}
	strings.write_string(&b, "</ul>\n")
	return strings.to_string(b)
}

all_post_indices :: proc(s: ^Site, limit := -1) -> []int {
	n := len(s.posts)
	if limit >= 0 && limit < n {
		n = limit
	}
	out := make([]int, n, context.temp_allocator)
	for i in 0 ..< n {
		out[i] = i
	}
	return out
}

// Wraps a content fragment in base.html.
Page :: struct {
	title:       string, // <title>, already plain text
	heading:     string, // optional <h1> inside the article
	description: string,
	canonical:   string, // absolute URL
	active_nav:  string,
	content:     string, // raw HTML
}

layout :: proc(s: ^Site, t: Templates, p: Page) -> string {
	title := p.title == "" ? s.title : fmt.tprintf("%s · %s", p.title, s.title)

	vars := make(map[string]string, context.temp_allocator)
	vars["title"] = esc(title, context.temp_allocator)
	vars["description"] = esc(
		p.description == "" ? s.description : p.description,
		context.temp_allocator,
	)
	vars["canonical"] = esc(p.canonical, context.temp_allocator)
	vars["handle_html"] = handle_html(s.handle)
	vars["nav"] = nav_html(p.active_nav)
	vars["content"] = p.content
	vars["author"] = esc(s.author, context.temp_allocator)
	vars["year"] = fmt.tprintf("%d", 2026)

	return render_template(t["base"], vars)
}

// Splits a leading `~/` off the handle so the tilde can be accented.
@(private = "file")
handle_html :: proc(handle: string) -> string {
	if strings.has_prefix(handle, "~/") {
		return fmt.tprintf(
			`<span class="sigil">~</span>/%s`,
			esc(handle[2:], context.temp_allocator),
		)
	}
	return esc(handle, context.temp_allocator)
}

render_index :: proc(s: ^Site, t: Templates) -> string {
	vars := make(map[string]string, context.temp_allocator)
	vars["site_title"] = esc(s.author, context.temp_allocator)
	vars["blurb"] = esc(s.blurb, context.temp_allocator)
	vars["series"] = series_html(s)
	vars["posts"] = post_rows_html(s, all_post_indices(s, HOME_POST_LIMIT))

	more := ""
	if len(s.posts) > HOME_POST_LIMIT {
		more = fmt.tprintf(`<a class="more" href="/blog/">all %d posts &rarr;</a>`, len(s.posts))
	}
	vars["more"] = more

	content := render_template(t["index"], vars, context.temp_allocator)
	return layout(
		s,
		t,
		Page{canonical = fmt.tprintf("%s/", s.base_url), active_nav = "home", content = content},
	)
}

render_blog_list :: proc(s: ^Site, t: Templates) -> string {
	vars := make(map[string]string, context.temp_allocator)
	vars["heading"] = "posts"
	vars["intro"] = len(s.posts) == 0 ? "<p>Nothing published yet.</p>" : ""
	vars["posts"] = post_rows_html(s, all_post_indices(s))

	content := render_template(t["list"], vars, context.temp_allocator)
	return layout(
		s,
		t,
		Page {
			title = "Posts",
			description = fmt.tprintf("All %d posts by %s.", len(s.posts), s.author),
			canonical = fmt.tprintf("%s/blog/", s.base_url),
			active_nav = "blog",
			content = content,
		},
	)
}

render_post :: proc(s: ^Site, t: Templates, idx: int) -> string {
	p := s.posts[idx]

	meta := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(
		&meta,
		`<time datetime="%s">%s</time>`,
		date_iso(p.date, context.temp_allocator),
		date_long(p.date, context.temp_allocator),
	)

	if p.series != "" {
		if ser := find_series(s, p.series); ser != nil {
			part := ""
			if p.part > 0 {
				part = fmt.tprintf(" &middot; part %d", p.part)
			}
			fmt.sbprintf(
				&meta,
				` &middot; <a href="%s">%s</a>%s`,
				ser.url,
				esc(ser.title, context.temp_allocator),
				part,
			)
		}
	}
	if p.draft {
		strings.write_string(&meta, ` &middot; <span class="tag draft">draft</span>`)
	}
	// Tags are validated against content/tags.txt at load time, so every one of
	// them resolves; the brackets around each chip come from the stylesheet.
	if len(p.tags) > 0 {
		strings.write_string(&meta, ` &middot; `)
		for name in p.tags {
			t := find_tag(s, name)
			if t == nil {continue}
			fmt.sbprintf(
				&meta,
				`<a class="tag" href="%s">%s</a>`,
				t.url,
				esc(t.slug, context.temp_allocator),
			)
		}
	}

	vars := make(map[string]string, context.temp_allocator)
	vars["heading"] = esc(p.title, context.temp_allocator)
	vars["meta"] = strings.to_string(meta)
	vars["body"] = p.body_html
	vars["nextprev"] = post_nextprev_html(s, idx)

	content := render_template(t["post"], vars, context.temp_allocator)
	return layout(
		s,
		t,
		Page {
			title = p.title,
			description = p.summary,
			canonical = fmt.tprintf("%s%s", s.base_url, p.url),
			active_nav = "blog",
			content = content,
		},
	)
}

// Newer / older links. Posts are sorted newest-first, so idx-1 is newer.
@(private = "file")
post_nextprev_html :: proc(s: ^Site, idx: int) -> string {
	if len(s.posts) < 2 {
		return ""
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `<nav class="nextprev">`)
	if idx > 0 {
		fmt.sbprintf(
			&b,
			`<a class="newer" href="%s">&larr; %s</a>`,
			s.posts[idx - 1].url,
			esc(s.posts[idx - 1].title, context.temp_allocator),
		)
	}
	if idx + 1 < len(s.posts) {
		fmt.sbprintf(
			&b,
			`<a class="older" href="%s">%s &rarr;</a>`,
			s.posts[idx + 1].url,
			esc(s.posts[idx + 1].title, context.temp_allocator),
		)
	}
	strings.write_string(&b, `</nav>`)
	return strings.to_string(b)
}

render_series_index :: proc(s: ^Site, t: Templates) -> string {
	vars := make(map[string]string, context.temp_allocator)
	vars["heading"] = "series"
	vars["intro"] = len(s.series) == 0 ? "<p>No series yet.</p>" : ""
	vars["posts"] = series_detail_html(s)

	content := render_template(t["list"], vars, context.temp_allocator)
	return layout(
		s,
		t,
		Page {
			title = "Series",
			description = "Multi-part writing, grouped.",
			canonical = fmt.tprintf("%s/series/", s.base_url),
			active_nav = "blog",
			content = content,
		},
	)
}

// On /series/ each series gets its title, summary and post count.
@(private = "file")
series_detail_html :: proc(s: ^Site) -> string {
	b := strings.builder_make()
	strings.write_string(&b, `<ul class="series-detail">`)
	strings.write_byte(&b, '\n')
	for ser in s.series {
		n := len(ser.post_idx)
		fmt.sbprintf(
			&b,
			"<li><a href=\"%s\"><span class=\"name\">%s</span>" +
			"<span class=\"n\">%d post%s%s</span></a>",
			ser.url,
			esc(ser.title, context.temp_allocator),
			n,
			n == 1 ? "" : "s",
			ser.status == "" ? "" : fmt.tprintf(" &middot; %s", esc(ser.status, context.temp_allocator)),
		)
		if ser.summary != "" {
			fmt.sbprintf(
				&b,
				"<p class=\"summary\">%s</p>",
				esc(ser.summary, context.temp_allocator),
			)
		}
		strings.write_string(&b, "</li>\n")
	}
	strings.write_string(&b, "</ul>\n")
	return strings.to_string(b)
}

render_series_page :: proc(s: ^Site, t: Templates, si: int) -> string {
	ser := s.series[si]

	meta := strings.builder_make(context.temp_allocator)
	n := len(ser.post_idx)
	fmt.sbprintf(&meta, "%d post%s", n, n == 1 ? "" : "s")
	if ser.status != "" {
		fmt.sbprintf(&meta, " &middot; %s", esc(ser.status, context.temp_allocator))
	}

	vars := make(map[string]string, context.temp_allocator)
	vars["heading"] = esc(ser.title, context.temp_allocator)
	vars["meta"] = strings.to_string(meta)
	vars["body"] = ser.body_html
	// Series posts read oldest-first, and the tag would be redundant here.
	vars["posts"] =
		n == 0 ? "<p>No posts in this series yet.</p>" : post_rows_html(s, ser.post_idx[:], false)

	content := render_template(t["series"], vars, context.temp_allocator)
	return layout(
		s,
		t,
		Page {
			title = ser.title,
			description = ser.summary,
			canonical = fmt.tprintf("%s%s", s.base_url, ser.url),
			active_nav = "blog",
			content = content,
		},
	)
}

render_tags_index :: proc(s: ^Site, t: Templates) -> string {
	used := 0
	for tag in s.tags {
		if len(tag.post_idx) > 0 {
			used += 1
		}
	}

	vars := make(map[string]string, context.temp_allocator)
	vars["heading"] = "tags"
	vars["intro"] = used == 0 ? "<p>Nothing tagged yet.</p>" : ""
	vars["posts"] = tag_grid_html(s)

	content := render_template(t["list"], vars, context.temp_allocator)
	return layout(
		s,
		t,
		Page {
			title = "Tags",
			description = fmt.tprintf("All %d tags in use.", used),
			canonical = fmt.tprintf("%s/tags/", s.base_url),
			active_nav = "tags",
			content = content,
		},
	)
}

// The same grid the homepage uses for series: slug on the left, count on the
// right. A tag nobody has used yet is registered but has no page, so it is
// left out rather than linked into a 404.
@(private = "file")
tag_grid_html :: proc(s: ^Site) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "<ul class=\"series\">\n")
	for tag in s.tags {
		n := len(tag.post_idx)
		if n == 0 {continue}
		fmt.sbprintf(
			&b,
			"<li><a href=\"%s\"><span class=\"name\">%s</span><span class=\"n\">%d post%s</span></a></li>\n",
			tag.url,
			esc(tag.slug, context.temp_allocator),
			n,
			n == 1 ? "" : "s",
		)
	}
	strings.write_string(&b, "</ul>\n")
	return strings.to_string(b)
}

render_tag_page :: proc(s: ^Site, t: Templates, ti: int) -> string {
	tag := s.tags[ti]
	n := len(tag.post_idx)

	vars := make(map[string]string, context.temp_allocator)
	vars["heading"] = esc(tag.slug, context.temp_allocator)
	vars["intro"] = ""
	vars["posts"] = post_rows_html(s, tag.post_idx[:])

	content := render_template(t["list"], vars, context.temp_allocator)
	return layout(
		s,
		t,
		Page {
			title = fmt.tprintf("#%s", tag.slug),
			description = fmt.tprintf("%d post%s tagged %s.", n, n == 1 ? "" : "s", tag.slug),
			canonical = fmt.tprintf("%s%s", s.base_url, tag.url),
			active_nav = "tags",
			content = content,
		},
	)
}

render_about :: proc(s: ^Site, t: Templates) -> string {
	vars := make(map[string]string, context.temp_allocator)
	vars["heading"] = "about"
	vars["body"] = s.about_html

	content := render_template(t["page"], vars, context.temp_allocator)
	return layout(
		s,
		t,
		Page {
			title = "About",
			description = s.blurb,
			canonical = fmt.tprintf("%s/about/", s.base_url),
			active_nav = "about",
			content = content,
		},
	)
}

render_sitemap :: proc(s: ^Site) -> string {
	b := strings.builder_make()
	strings.write_string(&b, `<?xml version="1.0" encoding="utf-8"?>`)
	strings.write_byte(&b, '\n')
	strings.write_string(&b, `<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">`)
	strings.write_byte(&b, '\n')

	add :: proc(b: ^strings.Builder, base, path, lastmod: string) {
		fmt.sbprintf(b, "<url><loc>%s%s</loc>", base, path)
		if lastmod != "" {
			fmt.sbprintf(b, "<lastmod>%s</lastmod>", lastmod)
		}
		strings.write_string(b, "</url>\n")
	}

	add(&b, s.base_url, "/", "")
	add(&b, s.base_url, "/about/", "")
	add(&b, s.base_url, "/blog/", "")
	if len(s.series) > 0 {
		add(&b, s.base_url, "/series/", "")
	}
	for ser in s.series {
		add(&b, s.base_url, ser.url, "")
	}
	if len(s.tags) > 0 {
		add(&b, s.base_url, "/tags/", "")
	}
	for tag in s.tags {
		if len(tag.post_idx) == 0 {continue}
		add(&b, s.base_url, tag.url, "")
	}
	for p in s.posts {
		if p.draft {continue}
		add(&b, s.base_url, p.url, date_iso(p.date, context.temp_allocator))
	}

	strings.write_string(&b, "</urlset>\n")
	return strings.to_string(b)
}
