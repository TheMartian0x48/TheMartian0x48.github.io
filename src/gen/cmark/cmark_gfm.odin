// Bindings for cmark-gfm (github/cmark-gfm), verified against 0.29.0.gfm.14.
//
// vendor:commonmark cannot be used here. It binds plain cmark, whose
// `cmark_render_html(root, options)` takes two arguments; cmark-gfm's takes a
// third `cmark_llist *extensions`. Calling the vendored declaration against
// libcmark-gfm would push a garbage pointer. Plain cmark also has no tables and
// no footnotes, which is the whole reason we are on gfm.
//
// Link with: -extra-linker-flags:"-L/opt/homebrew/lib"
package cmark

import "core:c"
import "core:strings"

when ODIN_OS == .Darwin || ODIN_OS == .Linux {
	foreign import lib "system:cmark-gfm"
	foreign import ext_lib "system:cmark-gfm-extensions"
} else {
	#panic("cmark-gfm bindings are only wired up for Darwin and Linux")
}

// Opaque handles.
Node :: struct {}
Parser :: struct {}
Iter :: struct {}
Syntax_Extension :: struct {}

LList :: struct {
	next: ^LList,
	data: rawptr,
}

Mem :: struct {
	calloc:  proc "c" (count, size: c.size_t) -> rawptr,
	realloc: proc "c" (ptr: rawptr, size: c.size_t) -> rawptr,
	free:    proc "c" (ptr: rawptr),
}

// Option bit positions, matching the CMARK_OPT_* shifts in cmark-gfm.h.
// Values are shift counts, so the bit_set below produces the right int.
Option :: enum c.int {
	Source_Position               = 1, // 1 << 1
	Hard_Breaks                   = 2,
	Safe                          = 3,
	No_Breaks                     = 4,
	Normalize                     = 8,
	Validate_UTF8                 = 9,
	Smart                         = 10,
	Github_Pre_Lang               = 11,
	Liberal_HTML_Tag              = 12,
	Footnotes                     = 13,
	Strikethrough_Double_Tilde    = 14,
	Table_Prefer_Style_Attributes = 15,
	Full_Info_String              = 16,
	Unsafe                        = 17,
}
Options :: bit_set[Option;c.int]

DEFAULT_OPTIONS :: Options{}

// cmark-gfm tags node types with a 2-bit class in the high bits, unlike plain
// cmark's flat enum. Getting this wrong silently mismatches every node test.
NODE_TYPE_PRESENT :: 0x8000
NODE_TYPE_BLOCK :: 0x8000 // PRESENT | 0x0000
NODE_TYPE_INLINE :: 0xc000 // PRESENT | 0x4000
NODE_TYPE_MASK :: 0xc000

Node_Type :: enum u16 {
	None                = 0x0000,

	// Blocks
	Document            = NODE_TYPE_BLOCK | 0x0001,
	Block_Quote         = NODE_TYPE_BLOCK | 0x0002,
	List                = NODE_TYPE_BLOCK | 0x0003,
	Item                = NODE_TYPE_BLOCK | 0x0004,
	Code_Block          = NODE_TYPE_BLOCK | 0x0005,
	HTML_Block          = NODE_TYPE_BLOCK | 0x0006,
	Custom_Block        = NODE_TYPE_BLOCK | 0x0007,
	Paragraph           = NODE_TYPE_BLOCK | 0x0008,
	Heading             = NODE_TYPE_BLOCK | 0x0009,
	Thematic_Break      = NODE_TYPE_BLOCK | 0x000a,
	Footnote_Definition = NODE_TYPE_BLOCK | 0x000b,

	// Inlines
	Text                = NODE_TYPE_INLINE | 0x0001,
	Soft_Break          = NODE_TYPE_INLINE | 0x0002,
	Line_Break          = NODE_TYPE_INLINE | 0x0003,
	Code                = NODE_TYPE_INLINE | 0x0004,
	HTML_Inline         = NODE_TYPE_INLINE | 0x0005,
	Custom_Inline       = NODE_TYPE_INLINE | 0x0006,
	Emph                = NODE_TYPE_INLINE | 0x0007,
	Strong              = NODE_TYPE_INLINE | 0x0008,
	Link                = NODE_TYPE_INLINE | 0x0009,
	Image               = NODE_TYPE_INLINE | 0x000a,
	Footnote_Reference  = NODE_TYPE_INLINE | 0x000b,
}

Event_Type :: enum c.int {
	None  = 0,
	Done  = 1,
	Enter = 2,
	Exit  = 3,
}

@(default_calling_convention = "c", link_prefix = "cmark_")
foreign lib {
	get_default_mem_allocator :: proc() -> ^Mem ---

	// Parsing
	parser_new :: proc(options: Options) -> ^Parser ---
	parser_free :: proc(parser: ^Parser) ---
	parser_feed :: proc(parser: ^Parser, buffer: [^]byte, len: c.size_t) ---
	parser_finish :: proc(parser: ^Parser) -> ^Node ---

	// Syntax extensions (declared in cmark-gfm-extension_api.h, same library)
	find_syntax_extension :: proc(name: cstring) -> ^Syntax_Extension ---
	parser_attach_syntax_extension :: proc(parser: ^Parser, extension: ^Syntax_Extension) -> c.int ---
	parser_get_syntax_extensions :: proc(parser: ^Parser) -> ^LList ---

	// Rendering. Note the third parameter.
	render_html :: proc(root: ^Node, options: Options, extensions: ^LList) -> [^]byte ---

	// Tree
	node_free :: proc(node: ^Node) ---
	node_new :: proc(type: Node_Type) -> ^Node ---
	node_get_type :: proc(node: ^Node) -> Node_Type ---
	node_get_literal :: proc(node: ^Node) -> cstring ---
	node_set_literal :: proc(node: ^Node, content: cstring) -> c.int ---
	node_get_fence_info :: proc(node: ^Node) -> cstring ---
	node_parent :: proc(node: ^Node) -> ^Node ---
	node_first_child :: proc(node: ^Node) -> ^Node ---
	node_next :: proc(node: ^Node) -> ^Node ---
	node_unlink :: proc(node: ^Node) ---
	node_replace :: proc(oldnode, newnode: ^Node) -> c.int ---
	node_insert_before :: proc(node, sibling: ^Node) -> c.int ---
	node_insert_after :: proc(node, sibling: ^Node) -> c.int ---

	// Iteration
	iter_new :: proc(root: ^Node) -> ^Iter ---
	iter_free :: proc(iter: ^Iter) ---
	iter_next :: proc(iter: ^Iter) -> Event_Type ---
	iter_get_node :: proc(iter: ^Iter) -> ^Node ---
}

@(default_calling_convention = "c")
foreign ext_lib {
	cmark_gfm_core_extensions_ensure_registered :: proc() ---
}

// The GFM extensions we attach to every parse.
//   table         - pipe tables
//   strikethrough - ~~text~~
//   autolink      - bare URLs
//   tagfilter     - neuters <script>, <iframe>, ... in raw HTML
//   tasklist      - - [ ] / - [x]
// Footnotes are not an extension; they are the .Footnotes option.
EXTENSIONS :: []cstring{"table", "strikethrough", "autolink", "tagfilter", "tasklist"}

@(private)
registered: bool

ensure_registered :: proc() {
	if !registered {
		cmark_gfm_core_extensions_ensure_registered()
		registered = true
	}
}

// Frees a buffer returned by render_html, using cmark's own allocator rather
// than assuming it is libc's.
free_rendered :: proc(buf: [^]byte) {
	if buf != nil {
		get_default_mem_allocator().free(rawptr(buf))
	}
}

Document :: struct {
	root:       ^Node,
	parser:     ^Parser,
	extensions: ^LList,
}

// Parses `src` with all GFM extensions attached. The parser is kept alive
// because render_html needs its extension list; call `destroy` when done.
parse :: proc(src: string, options: Options) -> Document {
	ensure_registered()

	parser := parser_new(options)
	for name in EXTENSIONS {
		if ext := find_syntax_extension(name); ext != nil {
			parser_attach_syntax_extension(parser, ext)
		}
	}

	if len(src) > 0 {
		parser_feed(parser, raw_data(src), c.size_t(len(src)))
	}

	return Document {
		root = parser_finish(parser),
		parser = parser,
		extensions = parser_get_syntax_extensions(parser),
	}
}

destroy :: proc(doc: ^Document) {
	if doc.root != nil {node_free(doc.root); doc.root = nil}
	if doc.parser != nil {parser_free(doc.parser); doc.parser = nil}
}

// Renders the document to HTML, copied into `allocator`.
to_html :: proc(doc: ^Document, options: Options, allocator := context.allocator) -> string {
	buf := render_html(doc.root, options, doc.extensions)
	defer free_rendered(buf)
	return strings.clone(string(cstring(buf)), allocator)
}

// Reads a node's literal text, or "" when it has none.
literal :: proc(node: ^Node) -> string {
	s := node_get_literal(node)
	return "" if s == nil else string(s)
}

// Reads a fenced code block's info string, or "" when unfenced.
fence_info :: proc(node: ^Node) -> string {
	s := node_get_fence_info(node)
	return "" if s == nil else string(s)
}
