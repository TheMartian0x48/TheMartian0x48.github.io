package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

CONTENT_DIR :: "content"
POSTS_DIR :: "content/posts"
SERIES_DIR :: "content/series"
ABOUT_PATH :: "content/about.md"
CONFIG_PATH :: "content/site.conf"
TAGS_PATH :: "content/tags.txt"

Post :: struct {
	slug:      string,
	title:     string,
	summary:   string,
	date:      Date,
	series:    string, // series slug, or ""
	part:      int,
	tags:      []string,
	draft:     bool,
	body_md:   string,
	body_html: string,
	source:    string,
	url:       string,
}

Series :: struct {
	slug:      string,
	title:     string,
	status:    string, // "ongoing" | "complete" | ""
	summary:   string,
	body_md:   string,
	body_html: string,
	url:       string,
	post_idx:  [dynamic]int, // indices into Site.posts, in reading order
}

Tag :: struct {
	slug:     string, // canonical spelling, exactly as content/tags.txt has it
	url:      string,
	post_idx: [dynamic]int, // indices into Site.posts, newest first
}

Site :: struct {
	title:       string,
	handle:      string,
	author:      string,
	description: string,
	base_url:    string,
	blurb:       string, // the homepage intro line
	about_md:    string,
	about_html:  string,
	posts:       [dynamic]Post,
	series:      [dynamic]Series,
	tags:        [dynamic]Tag,
}

site_load_config :: proc(s: ^Site) {
	// Defaults, overridden by content/site.conf.
	s.title = "TheMartian0x48"
	s.handle = "~/TheMartian0x48"
	s.author = "Aditya Kumar Singh"
	s.description = "Software engineer and motorcyclist writing about systems, languages and long roads."
	s.base_url = "https://themartian0x48.github.io"
	s.blurb = s.description

	data, err := os.read_entire_file_from_path(CONFIG_PATH, context.allocator)
	if err != nil {
		return
	}
	meta, _, ok := split_frontmatter(string(data))
	if !ok {
		return
	}
	s.title = meta_str(meta, "title", s.title)
	s.handle = meta_str(meta, "handle", s.handle)
	s.author = meta_str(meta, "author", s.author)
	s.description = meta_str(meta, "description", s.description)
	s.base_url = strings.trim_right(meta_str(meta, "base_url", s.base_url), "/")
	s.blurb = meta_str(meta, "blurb", s.blurb)
}

// Strips a leading `YYYY-MM-DD-` from a filename stem and returns both parts,
// so `2026-12-20-writing-an-ssg.md` yields a date and the slug `writing-an-ssg`.
@(private = "file")
split_dated_name :: proc(stem: string) -> (date: Date, slug: string, dated: bool) {
	if len(stem) > 11 && stem[4] == '-' && stem[7] == '-' && stem[10] == '-' {
		if d, ok := parse_date(stem[:10]); ok {
			return d, stem[11:], true
		}
	}
	return {}, stem, false
}

@(private = "file")
markdown_files :: proc(dir: string) -> []os.File_Info {
	infos, err := os.read_directory_by_path(dir, -1, context.allocator)
	if err != nil {
		return nil
	}
	out := make([dynamic]os.File_Info, 0, len(infos), context.allocator)
	for fi in infos {
		if fi.type == .Directory {continue}
		if !strings.has_suffix(fi.name, ".md") {continue}
		if strings.has_prefix(fi.name, "_") || strings.has_prefix(fi.name, ".") {continue}
		append(&out, fi)
	}
	// Stable order so the build is reproducible regardless of the filesystem.
	slice.sort_by(out[:], proc(a, b: os.File_Info) -> bool {return a.name < b.name})
	return out[:]
}

load_series :: proc(s: ^Site) {
	for fi in markdown_files(SERIES_DIR) {
		data, err := os.read_entire_file_from_path(fi.fullpath, context.allocator)
		if err != nil {
			log_warn("cannot read %s: %v", fi.fullpath, err)
			continue
		}
		meta, body, ok := split_frontmatter(string(data))
		if !ok {
			log_warn("%s has an unterminated frontmatter block, skipping", fi.fullpath)
			continue
		}

		stem := strings.trim_suffix(fi.name, ".md")
		slug := meta_str(meta, "slug", stem)

		append(
			&s.series,
			Series {
				slug = slug,
				title = meta_str(meta, "title", slug),
				status = strings.to_lower(meta_str(meta, "status"), context.allocator),
				summary = meta_str(meta, "summary"),
				body_md = body,
				url = fmt.aprintf("/series/%s/", slug),
				post_idx = make([dynamic]int),
			},
		)
	}
}

load_posts :: proc(s: ^Site, include_drafts: bool) {
	for fi in markdown_files(POSTS_DIR) {
		data, err := os.read_entire_file_from_path(fi.fullpath, context.allocator)
		if err != nil {
			log_warn("cannot read %s: %v", fi.fullpath, err)
			continue
		}
		meta, body, ok := split_frontmatter(string(data))
		if !ok {
			log_warn("%s has an unterminated frontmatter block, skipping", fi.fullpath)
			continue
		}

		stem := strings.trim_suffix(fi.name, ".md")
		name_date, name_slug, dated := split_dated_name(stem)

		slug := meta_str(meta, "slug", name_slug)

		date := name_date
		if raw := meta_str(meta, "date"); raw != "" {
			if d, parsed := parse_date(raw); parsed {
				date = d
			} else {
				log_warn("%s: date %q is not YYYY-MM-DD", fi.name, raw)
			}
		} else if !dated {
			log_warn("%s has no date, and the filename has none either; skipping", fi.name)
			continue
		}

		title := meta_str(meta, "title")
		if title == "" {
			log_warn("%s has no title, using the slug", fi.name)
			title = slug
		}

		draft := meta_bool(meta, "draft")
		if draft && !include_drafts {
			continue
		}

		append(
			&s.posts,
			Post {
				slug = slug,
				title = title,
				summary = meta_str(meta, "summary"),
				date = date,
				series = meta_str(meta, "series"),
				part = meta_int(meta, "part"),
				tags = meta_list(meta, "tags"),
				draft = draft,
				body_md = body,
				source = fi.fullpath,
				url = fmt.aprintf("/blog/%s/", slug),
			},
		)
	}

	// Newest first everywhere a post list appears.
	slice.sort_by(s.posts[:], proc(a, b: Post) -> bool {
		if a.date != b.date {
			return date_before(b.date, a.date)
		}
		return a.slug < b.slug
	})
}

load_about :: proc(s: ^Site) {
	data, err := os.read_entire_file_from_path(ABOUT_PATH, context.allocator)
	if err != nil {
		log_warn("no %s found; the about page will be empty", ABOUT_PATH)
		return
	}
	meta, body, ok := split_frontmatter(string(data))
	if !ok {
		log_warn("%s has an unterminated frontmatter block", ABOUT_PATH)
		return
	}
	if b := meta_str(meta, "blurb"); b != "" {
		s.blurb = b
	}
	s.about_md = body
}

// Attaches posts to their series, ordered by `part` and falling back to date.
link_series :: proc(s: ^Site) {
	for i in 0 ..< len(s.posts) {
		slug := s.posts[i].series
		if slug == "" {continue}

		found := false
		for j in 0 ..< len(s.series) {
			if s.series[j].slug == slug {
				append(&s.series[j].post_idx, i)
				found = true
				break
			}
		}
		if !found {
			log_warn(
				"%s references series %q, which has no file in %s",
				s.posts[i].slug,
				slug,
				SERIES_DIR,
			)
		}
	}

	// slice.sort_by takes a non-capturing proc, so it cannot see `posts`.
	// Order explicitly instead.
	for j in 0 ..< len(s.series) {
		sort_series_posts(s.series[j].post_idx[:], s.posts[:])
	}
}

@(private = "file")
sort_series_posts :: proc(idx: []int, posts: []Post) {
	// Insertion sort: a series holds a handful of posts, not thousands.
	for i in 1 ..< len(idx) {
		cur := idx[i]
		j := i - 1
		for j >= 0 && series_post_after(posts[idx[j]], posts[cur]) {
			idx[j + 1] = idx[j]
			j -= 1
		}
		idx[j + 1] = cur
	}
}

// True when `a` should come after `b` within a series.
@(private = "file")
series_post_after :: proc(a, b: Post) -> bool {
	if a.part > 0 && b.part > 0 && a.part != b.part {
		return a.part > b.part
	}
	if a.date != b.date {
		return date_before(b.date, a.date)
	}
	return a.slug > b.slug
}

// Reads the tag vocabulary. Unlike every other loader here, a problem is fatal:
// the whole point of a fixed vocabulary is that it is the only way a tag can
// come into being, so a list that cannot be trusted is worse than no list.
//
// Nothing is normalised, by design. The writer picks the canonical spelling and
// the generator only ever accepts or refuses it, which is what stops the same
// tag existing twice under two spellings. The charset rule does most of that
// work on its own: `mathCalculus` cannot be registered at all, so no post can
// use it and then sit alongside `math-calculus`.
load_tags :: proc(s: ^Site) -> (ok: bool) {
	ok = true

	data, err := os.read_entire_file_from_path(TAGS_PATH, context.allocator)
	if err != nil {
		log_error("cannot read %s: %v", TAGS_PATH, err)
		return false
	}

	for raw, i in strings.split_lines(string(data), context.allocator) {
		line := strings.trim_space(raw)
		if line == "" || strings.has_prefix(line, "#") {continue}

		if !tag_well_formed(line) {
			log_error(
				"%s:%d: tag %q must be lowercase letters, digits and hyphens, and may not start or end with a hyphen",
				TAGS_PATH,
				i + 1,
				line,
			)
			ok = false
			continue
		}

		// Two entries that differ only in case or separators are the duplicate
		// this file exists to prevent, so they are rejected rather than merged.
		squashed := tag_squash(line, context.temp_allocator)
		clash := ""
		for t in s.tags {
			if t.slug == line {
				clash = t.slug
				break
			}
			if tag_squash(t.slug, context.temp_allocator) == squashed {
				clash = t.slug
				break
			}
		}
		if clash != "" {
			if clash == line {
				log_error("%s:%d: tag %q is listed twice", TAGS_PATH, i + 1, line)
			} else {
				log_error(
					"%s:%d: tag %q collides with %q; they differ only in case or separators, so keep one",
					TAGS_PATH,
					i + 1,
					line,
					clash,
				)
			}
			ok = false
			continue
		}

		append(
			&s.tags,
			Tag{slug = line, url = fmt.aprintf("/tags/%s/", line), post_idx = make([dynamic]int)},
		)
	}

	return ok
}

// Lowercase letters, digits and interior hyphens. Keeping tags to this set is
// what makes `/tags/<slug>/` safe to build by concatenation.
@(private = "file")
tag_well_formed :: proc(t: string) -> bool {
	if t == "" {
		return false
	}
	for i in 0 ..< len(t) {
		switch c := t[i]; {
		case c >= 'a' && c <= 'z', c >= '0' && c <= '9':
		case c == '-':
			if i == 0 || i == len(t) - 1 {
				return false
			}
		case:
			return false
		}
	}
	return true
}

// Case folded, separators dropped: `mathCalculus` and `math-calculus` both
// become `mathcalculus`. Used only to spot near-duplicates and to suggest a
// correction — never to rewrite what the writer typed.
@(private = "file")
tag_squash :: proc(t: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	for i in 0 ..< len(t) {
		switch c := t[i]; {
		case c >= 'A' && c <= 'Z':
			strings.write_byte(&b, c + ('a' - 'A'))
		case c >= 'a' && c <= 'z', c >= '0' && c <= '9':
			strings.write_byte(&b, c)
		}
	}
	return strings.to_string(b)
}

// Attaches posts to their tags. An unknown tag fails the build: dropping it
// with a warning is exactly how a typo becomes a second spelling of a tag.
link_tags :: proc(s: ^Site) -> (ok: bool) {
	ok = true
	for i in 0 ..< len(s.posts) {
		for name, n in s.posts[i].tags {
			// A repeat inside one post would list that post twice on the page.
			repeat := false
			for earlier in s.posts[i].tags[:n] {
				if earlier == name {
					repeat = true
					break
				}
			}
			if repeat {
				log_error("%s: tag %q is repeated", s.posts[i].source, name)
				ok = false
				continue
			}

			t := find_tag(s, name)
			if t == nil {
				log_error("%s: unknown tag %q", s.posts[i].source, name)
				if sug := suggest_tag(s, name); sug != "" {
					log_hint("did you mean %q?", sug)
				}
				log_hint("known tags live in %s, one per line", TAGS_PATH)
				ok = false
				continue
			}
			// Posts are already sorted newest-first, so ascending i preserves it.
			append(&t.post_idx, i)
		}
	}
	return ok
}

// The registered tag that differs from `name` only in case or separators.
@(private = "file")
suggest_tag :: proc(s: ^Site, name: string) -> string {
	squashed := tag_squash(name, context.temp_allocator)
	for t in s.tags {
		if tag_squash(t.slug, context.temp_allocator) == squashed {
			return t.slug
		}
	}
	return ""
}

find_tag :: proc(s: ^Site, slug: string) -> ^Tag {
	for i in 0 ..< len(s.tags) {
		if s.tags[i].slug == slug {
			return &s.tags[i]
		}
	}
	return nil
}

find_series :: proc(s: ^Site, slug: string) -> ^Series {
	for i in 0 ..< len(s.series) {
		if s.series[i].slug == slug {
			return &s.series[i]
		}
	}
	return nil
}
