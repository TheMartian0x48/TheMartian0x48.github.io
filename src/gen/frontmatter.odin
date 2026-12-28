package main

import "core:fmt"
import "core:strconv"
import "core:strings"

// Deliberately dumb frontmatter: flat `key: value` lines between `---` fences.
// No nesting, no lists, no quoting rules. A YAML parser would be a lot of code
// to support syntax we never write.
Meta :: map[string]string

Date :: struct {
	year:  int,
	month: int,
	day:   int,
}

MONTHS :: [13]string {
	"",
	"Jan",
	"Feb",
	"Mar",
	"Apr",
	"May",
	"Jun",
	"Jul",
	"Aug",
	"Sep",
	"Oct",
	"Nov",
	"Dec",
}

MONTHS_LONG :: [13]string {
	"",
	"January",
	"February",
	"March",
	"April",
	"May",
	"June",
	"July",
	"August",
	"September",
	"October",
	"November",
	"December",
}

// Splits frontmatter from body. When there is no frontmatter the whole input
// is treated as the body, which is what we want for plain pages.
split_frontmatter :: proc(
	src: string,
	allocator := context.allocator,
) -> (
	meta: Meta,
	body: string,
	ok: bool,
) {
	meta = make(Meta, allocator = allocator)

	rest := src
	// Tolerate a leading BOM or blank lines before the opening fence.
	if strings.has_prefix(rest, "\xef\xbb\xbf") {
		rest = rest[3:] // UTF-8 BOM
	}
	trimmed := strings.trim_left(rest, " \t\r\n")

	if !strings.has_prefix(trimmed, "---") {
		return meta, strings.clone(rest, allocator), true
	}

	// Skip the opening fence line.
	nl := strings.index_byte(trimmed, '\n')
	if nl < 0 {
		return meta, "", false
	}
	block := trimmed[nl + 1:]

	// Find the closing fence: a line that is exactly `---`.
	end := -1
	cursor := 0
	for cursor <= len(block) {
		line_end := strings.index_byte(block[cursor:], '\n')
		line: string
		next: int
		if line_end < 0 {
			line = block[cursor:]
			next = len(block) + 1
		} else {
			line = block[cursor:cursor + line_end]
			next = cursor + line_end + 1
		}
		if strings.trim_space(line) == "---" {
			end = cursor
			cursor = next
			break
		}
		cursor = next
	}

	if end < 0 {
		return meta, "", false
	}

	head := block[:end]
	for line in strings.split_lines_iterator(&head) {
		t := strings.trim_space(line)
		if t == "" || strings.has_prefix(t, "#") {
			continue
		}
		colon := strings.index_byte(t, ':')
		if colon <= 0 {
			log_warn("ignoring frontmatter line without a key: %q", t)
			continue
		}
		key := strings.to_lower(strings.trim_space(t[:colon]), allocator)
		val := strings.clone(strings.trim_space(t[colon + 1:]), allocator)
		meta[key] = val
	}

	body = strings.clone(block[cursor:], allocator)
	return meta, body, true
}

meta_str :: proc(m: Meta, key: string, fallback := "") -> string {
	if v, found := m[key]; found && v != "" {
		return v
	}
	return fallback
}

meta_int :: proc(m: Meta, key: string, fallback := 0) -> int {
	if v, found := m[key]; found && v != "" {
		if n, parsed := strconv.parse_int(strings.trim_space(v)); parsed {
			return n
		}
	}
	return fallback
}

meta_bool :: proc(m: Meta, key: string, fallback := false) -> bool {
	switch strings.to_lower(meta_str(m, key), context.temp_allocator) {
	case "true", "yes", "1":
		return true
	case "false", "no", "0":
		return false
	}
	return fallback
}

// Comma-separated list, e.g. `tags: odin, parsing`.
meta_list :: proc(m: Meta, key: string, allocator := context.allocator) -> []string {
	raw := meta_str(m, key)
	if raw == "" {
		return nil
	}
	parts := strings.split(raw, ",", allocator)
	out := make([dynamic]string, 0, len(parts), allocator)
	for p in parts {
		t := strings.trim_space(p)
		if t != "" {
			append(&out, strings.clone(t, allocator))
		}
	}
	delete(parts, allocator)
	return out[:]
}

// `YYYY-MM-DD`, the only date format we accept.
parse_date :: proc(s: string) -> (d: Date, ok: bool) {
	t := strings.trim_space(s)
	if len(t) < 10 {
		return {}, false
	}
	if t[4] != '-' || t[7] != '-' {
		return {}, false
	}
	y := strconv.parse_int(t[0:4]) or_return
	m := strconv.parse_int(t[5:7]) or_return
	dd := strconv.parse_int(t[8:10]) or_return
	if m < 1 || m > 12 || dd < 1 || dd > 31 {
		return {}, false
	}
	return Date{y, m, dd}, true
}

date_iso :: proc(d: Date, allocator := context.allocator) -> string {
	return fmt.aprintf("%04d-%02d-%02d", d.year, d.month, d.day, allocator = allocator)
}

// "20 Dec 2026" — what the post lists show.
date_short :: proc(d: Date, allocator := context.allocator) -> string {
	months := MONTHS
	m := d.month if d.month >= 1 && d.month <= 12 else 0
	return fmt.aprintf("%d %s %d", d.day, months[m], d.year, allocator = allocator)
}

// "20 December 2026" — what a post header shows.
date_long :: proc(d: Date, allocator := context.allocator) -> string {
	months := MONTHS_LONG
	m := d.month if d.month >= 1 && d.month <= 12 else 0
	return fmt.aprintf("%d %s %d", d.day, months[m], d.year, allocator = allocator)
}

date_before :: proc(a, b: Date) -> bool {
	if a.year != b.year {return a.year < b.year}
	if a.month != b.month {return a.month < b.month}
	return a.day < b.day
}
