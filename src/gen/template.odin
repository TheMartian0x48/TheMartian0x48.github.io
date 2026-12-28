package main

import "core:fmt"
import "core:os"
import "core:strings"

// `${key}` substitution, keeping the spirit of the generator/templates/template.txt
// that was already in this repo. Deliberately not a template language: there are
// no loops or conditionals, because the lists are built in Odin where they are
// easier to get right.

TEMPLATE_DIR :: "src/templates"

Templates :: map[string]string

templates_load :: proc() -> (t: Templates, ok: bool) {
	t = make(Templates)
	names := []string{"base", "index", "post", "list", "series", "page"}
	for name in names {
		path := fmt.tprintf("%s/%s.html", TEMPLATE_DIR, name)
		data, err := os.read_entire_file_from_path(path, context.allocator)
		if err != nil {
			log_error("missing template %s: %v", path, err)
			return t, false
		}
		t[name] = string(data)
	}
	return t, true
}

// Substitutes `${key}` for each entry in `vars`. An unknown placeholder is left
// in place and reported, which makes a typo loud instead of silent.
render_template :: proc(
	tpl: string,
	vars: map[string]string,
	allocator := context.allocator,
) -> string {
	b := strings.builder_make(allocator)

	i := 0
	for i < len(tpl) {
		open := strings.index(tpl[i:], "${")
		if open < 0 {
			strings.write_string(&b, tpl[i:])
			break
		}
		strings.write_string(&b, tpl[i:i + open])
		start := i + open + 2

		close := strings.index_byte(tpl[start:], '}')
		if close < 0 {
			// Unterminated: emit the rest verbatim.
			strings.write_string(&b, tpl[i + open:])
			break
		}

		key := tpl[start:start + close]
		if val, found := vars[key]; found {
			strings.write_string(&b, val)
		} else {
			log_warn("template placeholder ${%s} has no value", key)
			strings.write_string(&b, "${")
			strings.write_string(&b, key)
			strings.write_byte(&b, '}')
		}
		i = start + close + 1
	}

	return strings.to_string(b)
}

// Minimal HTML escaping for text that goes into markup or attributes.
esc :: proc(s: string, allocator := context.allocator) -> string {
	if !strings.contains_any(s, "&<>\"'") {
		return strings.clone(s, allocator)
	}
	b := strings.builder_make(allocator)
	for i in 0 ..< len(s) {
		switch s[i] {
		case '&':
			strings.write_string(&b, "&amp;")
		case '<':
			strings.write_string(&b, "&lt;")
		case '>':
			strings.write_string(&b, "&gt;")
		case '"':
			strings.write_string(&b, "&quot;")
		case '\'':
			strings.write_string(&b, "&#39;")
		case:
			strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

// Writes `html` to `<out>/<rel>`, creating directories as needed.
write_page :: proc(out_dir, rel, html: string) -> bool {
	path := rel == "" ? out_dir : fmt.tprintf("%s/%s", out_dir, rel)

	if dir := parent_dir(path); dir != "" {
		if err := os.make_directory_all(dir); err != nil {
			// Already existing is fine; anything else is not.
			if !os.is_directory(dir) {
				log_error("cannot create %s: %v", dir, err)
				return false
			}
		}
	}

	if err := os.write_entire_file_from_string(path, html); err != nil {
		log_error("cannot write %s: %v", path, err)
		return false
	}
	return true
}

@(private = "file")
parent_dir :: proc(path: string) -> string {
	idx := strings.last_index_byte(path, '/')
	return "" if idx <= 0 else path[:idx]
}
