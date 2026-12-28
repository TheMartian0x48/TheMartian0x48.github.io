package main

import "core:fmt"
import "core:os"
import "core:terminal"
import "core:terminal/ansi"
import "core:time"

// Build log. Progress goes to stdout, warnings and errors to stderr. Colour is
// on only when the terminal supports it, so redirected output and CI logs stay
// plain text.

RESET :: ansi.CSI + ansi.RESET + ansi.SGR
DIM :: ansi.CSI + ansi.FG_BRIGHT_BLACK + ansi.SGR
BOLD :: ansi.CSI + ansi.BOLD + ansi.SGR
GREEN :: ansi.CSI + ansi.FG_GREEN + ansi.SGR
YELLOW :: ansi.CSI + ansi.FG_YELLOW + ansi.SGR
RED :: ansi.CSI + ansi.FG_RED + ansi.SGR

// Width of the phase-name column, so the detail text lines up.
PHASE_WIDTH :: 9

Log :: struct {
	warnings: int,
	errors:   int,
	phase_at: time.Time,
}

@(private = "file")
lg: Log

use_color :: proc() -> bool {
	_, no_color := os.lookup_env("NO_COLOR", context.temp_allocator)
	return !no_color && terminal.color_enabled && terminal.is_terminal(os.stdout)
}

// Wraps `s` in a colour when the terminal wants one.
paint :: proc(code, s: string) -> string {
	if !use_color() {return s}
	return fmt.tprintf("%s%s%s", code, s, RESET)
}

log_start :: proc(out_dir: string, drafts: bool) {
	lg.phase_at = time.now()
	fmt.printfln(
		"%s %s%s",
		paint(BOLD, "gen"),
		paint(DIM, "→"),
		paint(DIM, fmt.tprintf(" %s%s", out_dir, drafts ? " (drafts included)" : "")),
	)
}

// Prints one finished phase: a tick, the phase name, what it did, and how long
// it took since the previous phase ended.
log_phase :: proc(name: string, detail: string = "", args: ..any) {
	now := time.now()
	ms := time.duration_milliseconds(time.diff(lg.phase_at, now))
	lg.phase_at = now

	text := len(args) > 0 ? fmt.tprintf(detail, ..args) : detail
	fmt.printfln(
		"%s %-*s %s %s",
		paint(GREEN, "✓"),
		PHASE_WIDTH,
		name,
		text,
		paint(DIM, fmt.tprintf("%.0fms", ms)),
	)
}

log_warn :: proc(format: string, args: ..any) {
	lg.warnings += 1
	fmt.eprintfln("%s %s", paint(YELLOW, "!"), fmt.tprintf(format, ..args))
}

log_error :: proc(format: string, args: ..any) {
	lg.errors += 1
	fmt.eprintfln("%s %s", paint(RED, "✗"), fmt.tprintf(format, ..args))
}

// Continuation line under a warning or error.
log_hint :: proc(format: string, args: ..any) {
	fmt.eprintfln("  %s", paint(DIM, fmt.tprintf(format, ..args)))
}

log_fatal :: proc(format: string, args: ..any) -> ! {
	log_error(format, ..args)
	fmt.eprintfln("%s", paint(RED, "build failed"))
	os.exit(1)
}

log_done :: proc(started: time.Time, written: int, out_dir: string, hits, misses: int) {
	ms := time.duration_milliseconds(time.since(started))
	warned := lg.warnings > 0 ? paint(YELLOW, fmt.tprintf(", %d warning(s)", lg.warnings)) : ""
	fmt.printfln(
		"%s %d file(s) written to %s %s%s",
		paint(GREEN, "done"),
		written,
		out_dir,
		paint(DIM, fmt.tprintf("in %.0fms, render cache %d hit / %d miss", ms, hits, misses)),
		warned,
	)
}
