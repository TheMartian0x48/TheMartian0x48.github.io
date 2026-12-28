package main

import cm "./cmark"
import "core:strings"

// Replaces every code block and every bit of math in a parsed document with
// static HTML from the Node bridge.
//
// Everything is driven off the AST rather than the raw markdown, which is what
// makes `$not math$` inside a fence safe: the scanner only ever looks at Text
// nodes, and the contents of a fence live in a Code_Block node while inline
// backticks live in a Code node. Neither is a Text node, so neither can be
// mistaken for math. A regex pass over the source would have to track fences
// itself and would still lose on the edge cases.
//
// This runs in two phases. `transform_collect` walks the tree and registers
// what needs rendering, mutating nothing — the HTML does not exist yet, because
// the whole site is rendered in a single Node batch. `transform_apply` splices
// the results in afterwards. Mutating during iteration would also invalidate
// the iterator.

Code_Slot :: struct {
	node: ^cm.Node,
	key:  string,
}

Block_Slot :: struct {
	node: ^cm.Node, // a Paragraph that is nothing but display math
	key:  string,
}

Piece :: struct {
	is_math: bool,
	text:    string, // literal text, or a cache key when is_math
}

Text_Slot :: struct {
	node:   ^cm.Node,
	pieces: []Piece,
}

Transform :: struct {
	code:   [dynamic]Code_Slot,
	blocks: [dynamic]Block_Slot,
	texts:  [dynamic]Text_Slot,
}

transform_destroy :: proc(t: ^Transform) {
	for slot in t.texts {delete(slot.pieces)}
	delete(t.code)
	delete(t.blocks)
	delete(t.texts)
}

transform_collect :: proc(r: ^Renderer, doc: ^cm.Document) -> Transform {
	t := Transform {
		code   = make([dynamic]Code_Slot),
		blocks = make([dynamic]Block_Slot),
		texts  = make([dynamic]Text_Slot),
	}

	// --- walk 1: code blocks, and paragraphs that are pure display math ---
	it := cm.iter_new(doc.root)
	for {
		ev := cm.iter_next(it)
		if ev == .Done {break}
		if ev != .Enter {continue}
		n := cm.iter_get_node(it)

		#partial switch cm.node_get_type(n) {
		case .Code_Block:
			lang := fence_language(cm.fence_info(n))
			append(&t.code, Code_Slot{node = n, key = want_code(r, lang, cm.literal(n))})

		case .Paragraph:
			// `$$ ... $$` alone in a paragraph, possibly across several lines,
			// becomes a real block element instead of being wedged into a <p>.
			if tex, is_block := paragraph_display_math(n); is_block {
				append(&t.blocks, Block_Slot{node = n, key = want_math(r, tex, true)})
			}
		}
	}
	cm.iter_free(it)

	// --- walk 2: inline math, skipping the paragraphs walk 1 already claimed ---
	it2 := cm.iter_new(doc.root)
	for {
		ev := cm.iter_next(it2)
		if ev == .Done {break}
		if ev != .Enter {continue}
		n := cm.iter_get_node(it2)
		if cm.node_get_type(n) != .Text {continue}

		// Those Text nodes are about to be freed with their parent paragraph;
		// touching them here would be a use-after-free in transform_apply.
		if claimed_by_block(&t, cm.node_parent(n)) {continue}

		if pieces := scan_inline_math(r, cm.literal(n)); len(pieces) > 0 {
			append(&t.texts, Text_Slot{node = n, pieces = pieces})
		}
	}
	cm.iter_free(it2)

	return t
}

// Splices rendered HTML into the tree. Must run after renderer_flush.
transform_apply :: proc(r: ^Renderer, t: ^Transform) {
	for slot in t.blocks {
		replace_with_html(slot.node, .HTML_Block, r, slot.key)
	}
	for slot in t.texts {
		splice_text(slot.node, slot.pieces, r)
	}
	for slot in t.code {
		replace_with_html(slot.node, .HTML_Block, r, slot.key)
	}
}

@(private = "file")
claimed_by_block :: proc(t: ^Transform, parent: ^cm.Node) -> bool {
	if parent == nil {return false}
	for slot in t.blocks {
		if slot.node == parent {return true}
	}
	return false
}

// Info strings can carry extras (```odin title=foo); the language is the first token.
@(private = "file")
fence_language :: proc(info: string) -> string {
	t := strings.trim_space(info)
	if t == "" {return ""}
	if sp := strings.index_any(t, " \t"); sp > 0 {
		return t[:sp]
	}
	return t
}

@(private = "file")
replace_with_html :: proc(node: ^cm.Node, kind: cm.Node_Type, r: ^Renderer, key: string) {
	repl := cm.node_new(kind)
	cstr := strings.clone_to_cstring(rendered(r, key), context.temp_allocator)
	cm.node_set_literal(repl, cstr)
	cm.node_insert_before(node, repl)
	cm.node_unlink(node)
	cm.node_free(node)
}

// Rebuilds a Text node as an alternating run of text and raw-HTML nodes.
@(private = "file")
splice_text :: proc(node: ^cm.Node, pieces: []Piece, r: ^Renderer) {
	for p in pieces {
		new_node: ^cm.Node
		if p.is_math {
			new_node = cm.node_new(.HTML_Inline)
			cm.node_set_literal(
				new_node,
				strings.clone_to_cstring(rendered(r, p.text), context.temp_allocator),
			)
		} else {
			// Plain text; cmark escapes Text nodes itself on render.
			new_node = cm.node_new(.Text)
			cm.node_set_literal(new_node, strings.clone_to_cstring(p.text, context.temp_allocator))
		}
		cm.node_insert_before(node, new_node)
	}
	cm.node_unlink(node)
	cm.node_free(node)
}

// True when a paragraph consists of nothing but `$$ ... $$`. Children are
// concatenated first, because a multi-line formula arrives as several Text
// nodes separated by Soft_Break.
@(private = "file")
paragraph_display_math :: proc(para: ^cm.Node) -> (tex: string, ok: bool) {
	b := strings.builder_make(context.temp_allocator)

	child := cm.node_first_child(para)
	for child != nil {
		#partial switch cm.node_get_type(child) {
		case .Text:
			strings.write_string(&b, cm.literal(child))
		case .Soft_Break, .Line_Break:
			strings.write_byte(&b, '\n')
		case:
			// Emphasis, code, a link: this is prose, not a formula.
			return "", false
		}
		child = cm.node_next(child)
	}

	s := strings.trim_space(strings.to_string(b))
	if len(s) < 5 {return "", false}
	if !strings.has_prefix(s, "$$") || !strings.has_suffix(s, "$$") {return "", false}

	inner := strings.trim_space(s[2:len(s) - 2])
	if inner == "" || strings.contains(inner, "$$") {return "", false}
	return inner, true
}

// Splits text into literal and math runs. Returns nil when there is no math,
// so ordinary Text nodes are left completely alone.
@(private = "file")
scan_inline_math :: proc(r: ^Renderer, text: string) -> []Piece {
	if !strings.contains(text, "$") {
		return nil
	}

	pieces := make([dynamic]Piece)
	lit := strings.builder_make(context.temp_allocator)
	found := false

	i := 0
	for i < len(text) {
		// A backslash-escaped dollar is just a dollar.
		if text[i] == '\\' && i + 1 < len(text) && text[i + 1] == '$' {
			strings.write_byte(&lit, '$')
			i += 2
			continue
		}

		if text[i] != '$' {
			strings.write_byte(&lit, text[i])
			i += 1
			continue
		}

		// `$$...$$` on a single line still means display math.
		if strings.has_prefix(text[i:], "$$") {
			if close := find_closing(text, i + 2, "$$"); close >= 0 {
				inner := text[i + 2:close]
				if strings.trim_space(inner) != "" {
					flush_literal(&pieces, &lit)
					append(&pieces, Piece{is_math = true, text = want_math(r, inner, true)})
					found = true
					i = close + 2
					continue
				}
			}
			strings.write_string(&lit, "$$")
			i += 2
			continue
		}

		// `$...$` inline. The opening `$` must be followed by something solid.
		if i + 1 < len(text) && !is_space_byte(text[i + 1]) {
			if close := find_closing(text, i + 1, "$"); close >= 0 {
				inner := text[i + 1:close]
				if strings.trim_space(inner) != "" {
					flush_literal(&pieces, &lit)
					append(&pieces, Piece{is_math = true, text = want_math(r, inner, false)})
					found = true
					i = close + 1
					continue
				}
			}
		}

		// Not math: a price, a shell variable, whatever. Leave it alone.
		strings.write_byte(&lit, '$')
		i += 1
	}

	if !found {
		delete(pieces)
		return nil
	}
	flush_literal(&pieces, &lit)
	return pieces[:]
}

@(private = "file")
flush_literal :: proc(pieces: ^[dynamic]Piece, lit: ^strings.Builder) {
	if strings.builder_len(lit^) > 0 {
		append(pieces, Piece{is_math = false, text = strings.clone(strings.to_string(lit^))})
		strings.builder_reset(lit)
	}
}

// Finds the closing delimiter, requiring the character before it to be
// non-space and the character after it not to be a digit. That keeps
// "$5 and $10" and "costs $20" out of the math path.
@(private = "file")
find_closing :: proc(text: string, from: int, delim: string) -> int {
	j := from
	for j < len(text) {
		idx := strings.index(text[j:], delim)
		if idx < 0 {return -1}
		at := j + idx

		if at > 0 && text[at - 1] == '\\' {
			j = at + len(delim)
			continue
		}
		if at == from {
			return -1 // empty delimiters
		}
		if is_space_byte(text[at - 1]) {
			j = at + len(delim)
			continue
		}
		after := at + len(delim)
		if after < len(text) && text[after] >= '0' && text[after] <= '9' {
			j = after
			continue
		}
		return at
	}
	return -1
}

@(private = "file")
is_space_byte :: proc(b: byte) -> bool {
	return b == ' ' || b == '\t' || b == '\n' || b == '\r'
}
