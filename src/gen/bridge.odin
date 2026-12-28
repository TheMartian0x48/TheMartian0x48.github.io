package main

import "core:encoding/json"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"

// The Node side renders code and math to static HTML. We batch every block in
// the whole site into one subprocess per build, and cache results on disk keyed
// by content hash so an unchanged post costs nothing on rebuild.

CACHE_PATH :: ".cache/render.json"
BATCH_IN :: ".cache/batch.json"
BATCH_OUT :: ".cache/batch-out.json"
BRIDGE_PATH :: "src/bridge/render.mjs"

Code_Request :: struct {
	id:   string,
	lang: string,
	src:  string,
}

Math_Request :: struct {
	id:      string,
	tex:     string,
	display: bool,
}

Batch :: struct {
	code: []Code_Request,
	math: []Math_Request,
}

Batch_Result :: struct {
	code: map[string]string,
	math: map[string]string,
}

Renderer :: struct {
	cache:        map[string]string,
	pending_code: map[string]Code_Request,
	pending_math: map[string]Math_Request,
	hits:         int,
	misses:       int,
	spawned:      bool,
}

renderer_init :: proc(r: ^Renderer) {
	r.cache = make(map[string]string)
	r.pending_code = make(map[string]Code_Request)
	r.pending_math = make(map[string]Math_Request)

	data, err := os.read_entire_file_from_path(CACHE_PATH, context.allocator)
	if err != nil {
		return // no cache yet; not an error
	}
	defer delete(data)

	parsed: map[string]string
	if json.unmarshal(data, &parsed) != nil {
		log_warn("%s is unreadable, starting from an empty cache", CACHE_PATH)
		return
	}
	for k, v in parsed {
		r.cache[strings.clone(k)] = strings.clone(v)
	}
	delete(parsed)
}

// 64-bit content hash. A collision would need billions of distinct blocks;
// this is a build cache, not a security boundary.
@(private = "file")
key_of :: proc(prefix: string, parts: ..string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for p in parts {
		strings.write_string(&b, p)
		strings.write_byte(&b, 0)
	}
	h := hash.fnv64a(transmute([]byte)strings.to_string(b))
	return fmt.aprintf("%s%016x", prefix, h)
}

// Registers a code block and returns the key to look it up by later.
// Identical blocks collapse to one request automatically.
want_code :: proc(r: ^Renderer, lang, src: string) -> string {
	k := key_of("c:", lang, src)
	if k in r.cache {
		r.hits += 1
		return k
	}
	if k not_in r.pending_code {
		r.misses += 1
		r.pending_code[strings.clone(k)] = Code_Request {
			id   = k,
			lang = lang,
			src  = src,
		}
	}
	return k
}

want_math :: proc(r: ^Renderer, tex: string, display: bool) -> string {
	k := key_of("m:", display ? "d" : "i", tex)
	if k in r.cache {
		r.hits += 1
		return k
	}
	if k not_in r.pending_math {
		r.misses += 1
		r.pending_math[strings.clone(k)] = Math_Request {
			id      = k,
			tex     = tex,
			display = display,
		}
	}
	return k
}

rendered :: proc(r: ^Renderer, key: string) -> string {
	if html, found := r.cache[key]; found {
		return html
	}
	return `<span class="math-error">[missing render]</span>`
}

// Runs the Node bridge over everything collected so far. Does nothing at all
// when the cache already covered the whole site.
renderer_flush :: proc(r: ^Renderer) -> bool {
	if len(r.pending_code) == 0 && len(r.pending_math) == 0 {
		return true
	}

	code := make([dynamic]Code_Request, 0, len(r.pending_code), context.temp_allocator)
	for _, v in r.pending_code {append(&code, v)}
	math := make([dynamic]Math_Request, 0, len(r.pending_math), context.temp_allocator)
	for _, v in r.pending_math {append(&math, v)}

	payload, merr := json.marshal(
		Batch{code = code[:], math = math[:]},
		{},
		context.temp_allocator,
	)
	if merr != nil {
		log_error("could not encode render batch: %v", merr)
		return false
	}

	os.make_directory_all(".cache")
	if werr := os.write_entire_file_from_bytes(BATCH_IN, payload); werr != nil {
		log_error("could not write %s: %v", BATCH_IN, werr)
		return false
	}

	// Redirect through files rather than pipes: a large batch written to a pipe
	// while the child is also writing to one is a deadlock waiting to happen.
	in_file, ierr := os.open(BATCH_IN, {.Read})
	if ierr != nil {
		log_error("could not reopen %s: %v", BATCH_IN, ierr)
		return false
	}
	defer os.close(in_file)

	out_file, oerr := os.create(BATCH_OUT)
	if oerr != nil {
		log_error("could not create %s: %v", BATCH_OUT, oerr)
		return false
	}

	proc_handle, perr := os.process_start(
		{command = {"node", BRIDGE_PATH}, stdin = in_file, stdout = out_file, stderr = os.stderr},
	)
	if perr != nil {
		os.close(out_file)
		log_error("could not start node: %v", perr)
		log_hint("is node on PATH, and has `npm install` been run in src/bridge?")
		return false
	}
	r.spawned = true

	state, werr2 := os.process_wait(proc_handle)
	os.close(out_file)
	if werr2 != nil {
		log_error("waiting on node failed: %v", werr2)
		return false
	}
	if !state.exited || state.exit_code != 0 {
		log_error("node bridge exited with code %d", state.exit_code)
		return false
	}

	data, rerr := os.read_entire_file_from_path(BATCH_OUT, context.allocator)
	if rerr != nil {
		log_error("could not read %s: %v", BATCH_OUT, rerr)
		return false
	}
	defer delete(data)

	result: Batch_Result
	if uerr := json.unmarshal(data, &result); uerr != nil {
		log_error("bridge output was not valid JSON: %v", uerr)
		return false
	}

	for k, v in result.code {r.cache[strings.clone(k)] = strings.clone(v)}
	for k, v in result.math {r.cache[strings.clone(k)] = strings.clone(v)}

	clear(&r.pending_code)
	clear(&r.pending_math)
	return renderer_save(r)
}

renderer_save :: proc(r: ^Renderer) -> bool {
	os.make_directory_all(".cache")
	data, err := json.marshal(r.cache, {pretty = false}, context.temp_allocator)
	if err != nil {
		log_warn("could not encode render cache: %v", err)
		return false
	}
	if werr := os.write_entire_file_from_bytes(CACHE_PATH, data); werr != nil {
		log_warn("could not write render cache: %v", werr)
		return false
	}
	return true
}
