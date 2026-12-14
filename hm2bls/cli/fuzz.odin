// fuzz: deterministic property/fuzz harness for the generation pipeline.
//
// Generates random valid and invalid inputs + settings (presets, tiny/odd
// map sizes, heightmap/colormap patterns incl. 16-bit, coloursets valid and
// malformed, ModTer gran/smooth, flora, optimize/owner/gapfill/ground,
// invalid path/flag/settings inputs), drives the real `hm.generate` path
// (plus `run_make` and the `parse_gen_flags`/`setup_opts` CLI parsers), and
// checks EVERY outcome:
//
//   * no crash/panic (the last case is written to <tmp>/last_case.txt so a
//     hard crash still names its seed);
//   * success -> the written .bls passes the structural validator (AGENTS.md
//     §4: exact header, description count, 64 palette lines with finite
//     0..1 values, Linecount == brick lines, strict 12-field brick lines,
//     OWNER-line parity, CRLF-only, no malformed lines);
//   * failure -> a non-empty clean error status, no partial output file;
//   * output temp cleanup (output removed, dir removable);
//   * determinism (periodic rerun must be byte-identical).
//
// Cases are addressed by (--seed, --skip): iteration `i` runs with an
// independent seed derived from (seed, skip + i), so a failure prints a
// repro command: `hm2bls-cli fuzz --seed <base> --skip <iter> --iters 1`.
package main

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import hm "../utils"

FUZZ_DEFAULT_ITERS :: 3000
FUZZ_DEFAULT_SEED :: 1
FUZZ_DEFAULT_SIZE :: 48
FUZZ_MAX_SIZE_LIMIT :: 128
FUZZ_MAX_FAILURES :: 25

Fuzz_Config :: struct {
	iters:      int,
	skip:       int,
	seed:       u64,
	max_size:   int,
	flag_cases: int, // 0 = auto (min(150, max(20, iters/20)))
	keep:       bool,
	verbose:    bool,
}

Fuzz_Kind :: enum {
	Valid,
	Invalid_Settings,
	Malformed_Colorset,
	Malformed_Path,
	Make,
}

Fuzz_Expect :: enum {
	Expect_Ok,
	Expect_Error,
	Either,
}

Fuzz_Case :: struct {
	iter:          int,
	seed:          u64,
	kind:          Fuzz_Kind,
	expect:        Fuzz_Expect,
	w:             int,
	h:             int,
	cm_w:          int,
	cm_h:          int,
	hm_kind:       int,
	hm_16:         bool,
	cm_kind:       int,
	cs_kind:       int, // -1 = valid colourset, 0..10 = malformed variant
	cs_count:      int,
	path_kind:     int, // -1 = untouched, 0..11 = bad-path variant
	setting_kind:  int, // -1 = untouched, 0..7 = invalid-settings variant
	out_is_dir:    bool,
	o:             Gen_Opts,
	desc:          string, // temp-allocated, valid for this iteration
}

Failure :: struct {
	iteration: int,
	seed:      u64,
	label:     string,
	detail:    string,
	desc:      string,
}

Fuzz_Stats :: struct {
	main_cases:         int,
	make_cases:         int,
	flag_cases:         int,
	settings_checks:    int,
	ok_saves:           int,
	clean_errors:       int,
	validator_calls:    int,
	validator_self_checks: int,
	determinism_checks: int,
	flag_ok:            int,
	flag_err:           int,
	flag_saves:         int,
	by_preset:          [5]int,
	by_preset_ok:       [5]int,
	failures:           int,
}

// ---------------------------------------------------------------------------
// flag parsing + usage
// ---------------------------------------------------------------------------

fuzz_usage :: proc() {
	fmt.println("fuzz options:")
	fmt.println("  --iters N (3000; main random cases)  --seed S (1)  --size N (48; max map dim)")
	fmt.println("  --skip K (0; start iteration, for reproducing a failure)")
	fmt.println("  --flags N (0 = auto; CLI flag-parser fuzz cases)  --keep (keep temp dir)")
	fmt.println("  --verbose (print every case)")
	fmt.println("  Each case must yield a valid .bls (AGENTS.md §4) or a clean error, never a crash.")
	fmt.println("  Repro a failed case: hm2bls-cli fuzz --seed <base> --skip <iter> --iters 1")
}

parse_fuzz_flags :: proc(args: []string) -> (cfg: Fuzz_Config, ok: bool) {
	cfg = Fuzz_Config{
		iters = FUZZ_DEFAULT_ITERS,
		skip = 0,
		seed = FUZZ_DEFAULT_SEED,
		max_size = FUZZ_DEFAULT_SIZE,
		flag_cases = 0,
		keep = false,
		verbose = false,
	}
	i := 0
	for i < len(args) {
		a := args[i]
		need := a == "--iters" || a == "--seed" || a == "--size" ||
			a == "--skip" || a == "--flags"
		val := ""
		if need {
			if i + 1 >= len(args) {
				fmt.printf("error: %s needs a value\n", a)
				return cfg, false
			}
			val = args[i + 1]
		}
		switch a {
		case "--iters":
			n, vok := strconv.parse_int(val)
			if !vok || n < 0 {
				fmt.printf("error: --iters needs a non-negative integer (got '%s')\n", val)
				return cfg, false
			}
			cfg.iters = n
		case "--seed":
			n, vok := strconv.parse_int(val)
			if !vok {
				fmt.printf("error: --seed needs an integer (got '%s')\n", val)
				return cfg, false
			}
			cfg.seed = u64(n)
		case "--size":
			n, vok := strconv.parse_int(val)
			if !vok || n < 1 || n > FUZZ_MAX_SIZE_LIMIT {
				fmt.printf("error: --size needs 1..%d (got '%s')\n", FUZZ_MAX_SIZE_LIMIT, val)
				return cfg, false
			}
			cfg.max_size = n
		case "--skip":
			n, vok := strconv.parse_int(val)
			if !vok || n < 0 {
				fmt.printf("error: --skip needs a non-negative integer (got '%s')\n", val)
				return cfg, false
			}
			cfg.skip = n
		case "--flags":
			n, vok := strconv.parse_int(val)
			if !vok || n < 0 {
				fmt.printf("error: --flags needs a non-negative integer (got '%s')\n", val)
				return cfg, false
			}
			cfg.flag_cases = n
		case "--keep":
			cfg.keep = true
		case "--verbose":
			cfg.verbose = true
		case:
			fmt.printf("error: unknown fuzz flag '%s'\n", a)
			return cfg, false
		}
		if need {
			i += 2
		} else {
			i += 1
		}
	}
	return cfg, true
}

// ---------------------------------------------------------------------------
// small RNG / path / os helpers
// ---------------------------------------------------------------------------

@(private)
fuzz_rng_int :: proc(gen: rand.Generator, lo, hi: int) -> int {
	if hi <= lo {
		return lo
	}
	return lo + rand.int_max(hi - lo + 1, gen)
}

@(private)
fuzz_rng_bool :: proc(gen: rand.Generator) -> bool {
	return rand.int_max(2, gen) == 1
}

@(private)
fuzz_rng_f32 :: proc(gen: rand.Generator) -> f32 {
	return rand.float32(gen)
}

@(private)
fuzz_mix_seed :: proc(base: u64, index: u64) -> u64 {
	x := base * 0x9E3779B97F4A7C15 + index * 0xBF58476D1CE4E5B9 + 0x94D049BB133111EB
	x ~= x >> 30
	x *= 0xBF58476D1CE4E5B9
	x ~= x >> 27
	x *= 0x94D049BB133111EB
	x ~= x >> 31
	return x
}

@(private)
fuzz_join :: proc(a, b: string) -> string {
	p, _ := filepath.join({a, b}, context.temp_allocator)
	return p
}

@(private)
fuzz_join_args :: proc(args: []string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for a, i in args {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		strings.write_string(&b, a)
	}
	return strings.to_string(b)
}

@(private)
fuzz_tmp_root :: proc() -> string {
	when ODIN_OS == .Windows {
		t := os.get_env("TEMP", context.temp_allocator)
		if len(t) > 0 {
			return t
		}
		t = os.get_env("TMP", context.temp_allocator)
		if len(t) > 0 {
			return t
		}
		return "."
	} else {
		t := os.get_env("TMPDIR", context.temp_allocator)
		if len(t) > 0 {
			return t
		}
		if os.exists("/tmp/opencode") {
			return "/tmp/opencode"
		}
		return "/tmp"
	}
}

@(private)
fuzz_null_device :: proc() -> string {
	when ODIN_OS == .Windows {
		return "NUL"
	} else {
		return "/dev/null"
	}
}

// fuzz_mute redirects os.stdout to the null device so expected error prints
// from the pipeline/flag parser do not flood the log. Restore with
// fuzz_unmute (always, even on an early return path).
@(private)
fuzz_mute :: proc(null_file: ^os.File) -> ^os.File {
	saved := os.stdout
	if null_file != nil {
		os.stdout = null_file
	}
	return saved
}

@(private)
fuzz_unmute :: proc(saved: ^os.File) {
	os.stdout = saved
}

@(private)
fuzz_read_bytes :: proc(path: string) -> ([]u8, bool) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		return nil, false
	}
	return data, true
}

@(private)
fuzz_write_text :: proc(path, text: string) -> bool {
	return os.write_entire_file(path, text) == nil
}

@(private)
fuzz_write_bytes :: proc(path: string, data: []u8) -> bool {
	return os.write_entire_file(path, data) == nil
}

@(private)
fuzz_files_equal :: proc(a_path, b_path: string) -> bool {
	a, aok := fuzz_read_bytes(a_path)
	if !aok {
		return false
	}
	b, bok := fuzz_read_bytes(b_path)
	if !bok {
		return false
	}
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private)
fuzz_copy_file :: proc(src, dst: string) -> bool {
	data, ok := fuzz_read_bytes(src)
	if !ok {
		return false
	}
	return fuzz_write_bytes(dst, data)
}

@(private)
fuzz_preset_name :: proc(p: hm.Brick_Preset) -> string {
	switch p {
	case .Default:
		return "default"
	case .Mini:
		return "mini"
	case .Mini_Tall:
		return "minitall"
	case .ModTerLayered:
		return "layered"
	case .ModTerFull:
		return "full"
	}
	return "?"
}

@(private)
fuzz_kind_name :: proc(k: Fuzz_Kind) -> string {
	switch k {
	case .Valid:
		return "valid"
	case .Invalid_Settings:
		return "invalid-settings"
	case .Malformed_Colorset:
		return "malformed-colorset"
	case .Malformed_Path:
		return "malformed-path"
	case .Make:
		return "make"
	}
	return "?"
}

// ---------------------------------------------------------------------------
// structural .bls validator (AGENTS.md §4, stricter than savecheck.sh)
// ---------------------------------------------------------------------------

// _fuzz_fixed_dec checks a fixed-decimal number: optional '-' (when allowed),
// >=1 integer digit, '.', exactly `frac` fractional digits, nothing else.
@(private)
_fuzz_fixed_dec :: proc(tok: string, frac: int, allow_neg: bool) -> bool {
	if len(tok) == 0 {
		return false
	}
	i := 0
	if tok[0] == '-' {
		if !allow_neg {
			return false
		}
		i = 1
	}
	int_digits := 0
	for i < len(tok) && tok[i] >= '0' && tok[i] <= '9' {
		i += 1
		int_digits += 1
	}
	if int_digits == 0 {
		return false
	}
	if i >= len(tok) || tok[i] != '.' {
		return false
	}
	i += 1
	for _ in 0 ..< frac {
		if i >= len(tok) || tok[i] < '0' || tok[i] > '9' {
			return false
		}
		i += 1
	}
	return i == len(tok)
}

@(private)
_fuzz_finite :: proc(v: f32) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

// _fuzz_next_line pulls one CRLF-terminated line starting at byte offset
// `pos` (the trailing CRLF is not included in the returned line). Pure
// substring slicing: no allocation, so validating a large save stays O(n)
// memory.
@(private)
_fuzz_next_line :: proc(s: string, pos: int) -> (line: string, next: int, ok: bool) {
	if pos >= len(s) {
		return "", pos, false
	}
	rel := strings.index(s[pos:], "\r\n")
	if rel < 0 {
		return "", pos, false
	}
	return s[pos:pos + rel], pos + rel + 2, true
}

// _fuzz_split_spaces splits body on single ASCII spaces without allocating,
// keeping empty tokens (so the double space of an empty print becomes token
// index 6 == ""). Returns the total token count; toks receives the first 12.
@(private)
_fuzz_split_spaces :: proc(body: string, toks: ^[12]string) -> int {
	count := 0
	i := 0
	for {
		st := i
		for i < len(body) && body[i] != ' ' {
			i += 1
		}
		if count < 12 {
			toks[count] = body[st:i]
		}
		count += 1
		if i >= len(body) {
			break
		}
		i += 1 // skip the separator space
		if i == len(body) {
			// trailing space: final empty token
			if count < 12 {
				toks[count] = ""
			}
			count += 1
			break
		}
	}
	return count
}

// validate_brick_line checks the strict brick-line shape:
//   <uiName>" <x:.2f> <y:.2f> <z:.1f> <angle 0..3> 0 <color 0..63> <print-or-empty> <fx> <sfx> <ray> <col> <ren>
// The empty print shows as a double space, i.e. token index 6 is "".
@(private)
validate_brick_line :: proc(line: string) -> (ok: bool, why: string) {
	q := strings.index_byte(line, '"')
	if q <= 0 {
		return false, "brick line missing uiName quote"
	}
	name := line[:q]
	for i in 0 ..< len(name) {
		b := name[i]
		if b < 0x20 || b == 0x7f {
			return false, "control byte in uiName"
		}
	}
	rest := line[q + 1:]
	if len(rest) < 2 || rest[0] != ' ' {
		return false, "brick line needs exactly one space after the quote"
	}
	body := rest[1:]
	for i in 0 ..< len(body) {
		b := body[i]
		if b == '"' || b == '\t' || b < 0x20 || b == 0x7f {
			return false, "quote or control byte after the uiName quote"
		}
	}
	toks: [12]string
	ntok := _fuzz_split_spaces(body, &toks)
	if ntok != 12 {
		return false, fmt.tprintf("expected 12 fields after quote, got %d", ntok)
	}
	required := [12]bool{true, true, true, true, true, true, false, true, true, true, true, true}
	for i in 0 ..< 12 {
		if required[i] && len(toks[i]) == 0 {
			return false, fmt.tprintf("empty brick field %d", i)
		}
	}
	if !_fuzz_fixed_dec(toks[0], 2, false) ||
		!_fuzz_fixed_dec(toks[1], 2, false) ||
		!_fuzz_fixed_dec(toks[2], 1, true) {
		return false, "x/y/z not in fixed-decimal form (%.2f %.2f %.1f)"
	}
	x, xok := strconv.parse_f32(toks[0])
	y, yok := strconv.parse_f32(toks[1])
	z, zok := strconv.parse_f32(toks[2])
	if !xok || !yok || !zok || !_fuzz_finite(x) || !_fuzz_finite(y) || !_fuzz_finite(z) {
		return false, "x/y/z not finite numbers"
	}
	if x < 0 || y < 0 {
		return false, "negative brick x/y"
	}
	angle, aok := strconv.parse_int(toks[3])
	if !aok || angle < 0 || angle > 3 {
		return false, "angle not in 0..3"
	}
	if toks[4] != "0" {
		return false, "isBaseplate field is not 0"
	}
	color, cok := strconv.parse_int(toks[5])
	if !cok || color < 0 || color > 63 {
		return false, "colorIndex not in 0..63"
	}
	fx, fxok := strconv.parse_int(toks[7])
	sfx, sfxok := strconv.parse_int(toks[8])
	ray, rayok := strconv.parse_int(toks[9])
	col, colok := strconv.parse_int(toks[10])
	ren, renok := strconv.parse_int(toks[11])
	if !fxok || !sfxok || !rayok || !colok || !renok {
		return false, "effect/flag field is not an integer"
	}
	if fx < 0 || fx > 15 || sfx < 0 || sfx > 15 {
		return false, "colorFx/shapeFx out of range"
	}
	if (ray != 0 && ray != 1) || (col != 0 && col != 1) || (ren != 0 && ren != 1) {
		return false, "raycast/collision/render flag not 0/1"
	}
	return true, ""
}

// validate_bls checks a generated save against AGENTS.md §4. Returns
// (true, "") when valid, else (false, reason) (reason is temp-allocated).
validate_bls :: proc(path: string, expect_owner: bool) -> (ok: bool, why: string) {
	if len(path) == 0 {
		return false, "empty output path"
	}
	data, rerr := os.read_entire_file(path, context.temp_allocator)
	if rerr != nil {
		return false, "cannot read output file"
	}
	s := string(data)
	if len(s) == 0 {
		return false, "empty output file"
	}
	// CRLF-only line endings.
	for i in 0 ..< len(s) {
		if s[i] == '\n' && (i == 0 || s[i - 1] != '\r') {
			return false, fmt.tprintf("bare LF at byte offset %d", i)
		}
		if s[i] == '\r' && (i + 1 >= len(s) || s[i + 1] != '\n') {
			return false, fmt.tprintf("bare CR at byte offset %d", i)
		}
	}
	if s[len(s) - 1] != '\n' {
		return false, "file does not end with CRLF"
	}
	pos := 0
	line_no := 1
	line: string
	npos: int
	lok: bool

	line, npos, lok = _fuzz_next_line(s, pos)
	if !lok || line != hm.BLS_HEADER {
		return false, "line 1 is not the exact header"
	}
	pos = npos
	line_no = 2

	line, npos, lok = _fuzz_next_line(s, pos)
	if !lok {
		return false, "missing description count line"
	}
	desc_n, dnok := strconv.parse_int(line)
	if !dnok || desc_n < 1 {
		return false, "line 2 is not a positive description count"
	}
	pos = npos
	line_no = 3
	for _ in 0 ..< desc_n {
		_, npos, lok = _fuzz_next_line(s, pos)
		if !lok {
			return false, "file truncated inside description lines"
		}
		pos = npos
		line_no += 1
	}
	for i in 0 ..< 64 {
		pl: string
		pl, npos, lok = _fuzz_next_line(s, pos)
		if !lok {
			return false, fmt.tprintf("file truncated before palette line %d", i)
		}
		pos = npos
		fields := strings.fields(pl, context.temp_allocator)
		if len(fields) != 4 {
			return false, fmt.tprintf("palette line %d has %d fields (need 4)", i, len(fields))
		}
		for f in fields {
			v, vok := strconv.parse_f32(f)
			if !vok || !_fuzz_finite(v) {
				return false, fmt.tprintf("palette line %d has a non-finite/non-numeric value", i)
			}
			if v < -0.000001 || v > 1.000001 {
				return false, fmt.tprintf("palette line %d value %v outside 0..1", i, v)
			}
		}
		line_no += 1
	}
	{
		lc_line: string
		lc_line, npos, lok = _fuzz_next_line(s, pos)
		if !lok {
			return false, "missing Linecount line"
		}
		pos = npos
		line_no += 1
		lc_fields := strings.fields(lc_line, context.temp_allocator)
		if len(lc_fields) != 2 || lc_fields[0] != "Linecount" {
			return false, "missing 'Linecount B' line after the palette"
		}
		brick_n, bnok := strconv.parse_int(lc_fields[1])
		if !bnok || brick_n < 0 {
			return false, "Linecount count is not a non-negative integer"
		}
		if brick_n < 1 {
			return false, "Linecount is 0 (generated maps always have bricks)"
		}
		brick_count := 0
		extra_count := 0
		for pos < len(s) {
			bl: string
			bl, npos, lok = _fuzz_next_line(s, pos)
			if !lok {
				return false, fmt.tprintf("line %d: not CRLF terminated", line_no)
			}
			if strings.has_prefix(bl, "+-") {
				if !strings.has_prefix(bl, "+-OWNER ") {
					return false, fmt.tprintf("line %d: unknown extra-data line", line_no)
				}
				id_txt := bl[len("+-OWNER "):]
				_, id_ok := strconv.parse_int(id_txt)
				if !id_ok {
					return false, fmt.tprintf("line %d: OWNER id is not an integer", line_no)
				}
				extra_count += 1
				pos = npos
				line_no += 1
				continue
			}
			bok, bwhy := validate_brick_line(bl)
			if !bok {
				return false, fmt.tprintf("line %d: %s", line_no, bwhy)
			}
			brick_count += 1
			pos = npos
			line_no += 1
		}
		if brick_count != brick_n {
			return false, fmt.tprintf("brick lines %d != Linecount %d", brick_count, brick_n)
		}
		if expect_owner {
			if extra_count != brick_count {
				return false, fmt.tprintf(
					"OWNER lines %d != bricks %d",
					extra_count,
					brick_count,
				)
			}
		} else if extra_count != 0 {
			return false, fmt.tprintf("unexpected OWNER lines (%d)", extra_count)
		}
	}
	return true, ""
}

// fuzz_validator_selftest proves the validator is not vacuous: one minimal
// valid save must pass, and a set of deliberately corrupted saves (each
// breaking exactly one AGENTS.md §4 rule) must all be rejected.
@(private)
fuzz_validator_selftest :: proc(
	dir: string,
	stats: ^Fuzz_Stats,
	fails: ^[dynamic]Failure,
) {
	build_save :: proc(brick_line: string, palette_override: string, owner: bool, crlf: string) -> string {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, hm.BLS_HEADER)
		strings.write_string(&b, crlf)
		strings.write_string(&b, "1")
		strings.write_string(&b, crlf)
		strings.write_string(&b, "Map Generated with hm2bls")
		strings.write_string(&b, crlf)
		for i in 0 ..< 64 {
			if i == 0 && len(palette_override) > 0 {
				strings.write_string(&b, palette_override)
			} else {
				strings.write_string(&b, "0.500000 0.250000 0.125000 1.000000")
			}
			strings.write_string(&b, crlf)
		}
		strings.write_string(&b, "Linecount 1")
		strings.write_string(&b, crlf)
		strings.write_string(&b, brick_line)
		strings.write_string(&b, crlf)
		if owner {
			strings.write_string(&b, "+-OWNER 42")
			strings.write_string(&b, crlf)
		}
		return strings.to_string(b)
	}
	good_brick :: "1x1x5\" 0.50 0.50 1.5 0 0 0  0 0 1 1 1"
	check_bad :: proc(
		dir: string,
		stats: ^Fuzz_Stats,
		fails: ^[dynamic]Failure,
		name, content: string,
		expect_owner: bool,
	) {
		path := fuzz_join(dir, name)
		_ = fuzz_write_text(path, content)
		stats.validator_self_checks += 1
		ok, _ := validate_bls(path, expect_owner)
		if ok {
			fc := Fuzz_Case{iter = -1, desc = name}
			fuzz_add_failure(fails, stats, &fc, "validator self-test: bad save accepted", name)
		}
		os.remove(path)
	}
	check_good :: proc(
		dir: string,
		stats: ^Fuzz_Stats,
		fails: ^[dynamic]Failure,
		name, content: string,
		expect_owner: bool,
	) {
		path := fuzz_join(dir, name)
		_ = fuzz_write_text(path, content)
		stats.validator_self_checks += 1
		ok, why := validate_bls(path, expect_owner)
		if !ok {
			fc := Fuzz_Case{iter = -1, desc = name}
			fuzz_add_failure(fails, stats, &fc, "validator self-test: good save rejected", why)
		}
		os.remove(path)
	}

	good := build_save(good_brick, "", false, "\r\n")
	check_good(dir, stats, fails, "selftest_good.bls", good, false)
	check_bad(dir, stats, fails, "selftest_owner_missing.bls", good, true)
	good_owner := build_save(good_brick, "", true, "\r\n")
	check_good(dir, stats, fails, "selftest_good_owner.bls", good_owner, true)
	check_bad(dir, stats, fails, "selftest_owner_unexpected.bls", good_owner, false)
	check_bad(
		dir,
		stats,
		fails,
		"selftest_nan_palette.bls",
		build_save(good_brick, "NaN 0.5 0.5 1.0", false, "\r\n"),
		false,
	)
	check_bad(
		dir,
		stats,
		fails,
		"selftest_palette_range.bls",
		build_save(good_brick, "2.0 0.5 0.5 1.0", false, "\r\n"),
		false,
	)
	check_bad(
		dir,
		stats,
		fails,
		"selftest_short_brick.bls",
		build_save("1x1x5\" 0.50 0.50 1.5 0 0 0  0 0 1 1", "", false, "\r\n"),
		false,
	)
	check_bad(
		dir,
		stats,
		fails,
		"selftest_space_print.bls",
		build_save("1x1x5\" 0.50 0.50 1.5 0 0 0 a b 0 0 1 1 1", "", false, "\r\n"),
		false,
	)
	check_bad(
		dir,
		stats,
		fails,
		"selftest_quote_print.bls",
		build_save("1x1x5\" 0.50 0.50 1.5 0 0 0 a\"b 0 0 1 1 1", "", false, "\r\n"),
		false,
	)
	check_bad(
		dir,
		stats,
		fails,
		"selftest_color_range.bls",
		build_save("1x1x5\" 0.50 0.50 1.5 0 0 64  0 0 1 1 1", "", false, "\r\n"),
		false,
	)
	check_bad(
		dir,
		stats,
		fails,
		"selftest_angle_range.bls",
		build_save("1x1x5\" 0.50 0.50 1.5 4 0 0  0 0 1 1 1", "", false, "\r\n"),
		false,
	)
	check_bad(
		dir,
		stats,
		fails,
		"selftest_lf_only.bls",
		build_save(good_brick, "", false, "\n"),
		false,
	)
	check_bad(
		dir,
		stats,
		fails,
		"selftest_bad_header.bls",
		fmt.tprintf("Not a Blockland save\r\n%s", good[len(hm.BLS_HEADER) + 2:]),
		false,
	)
}

// ---------------------------------------------------------------------------
// random input generators
// ---------------------------------------------------------------------------

@(private)
fuzz_write_hm :: proc(
	gen: rand.Generator,
	path: string,
	w, h, pattern: int,
	use16: bool,
) -> bool {
	n := w * h
	img := hm.ImageRGBA{
		width = w,
		height = h,
		pixel_bytes = 4,
		rgba = make([]u8, n * 4, context.temp_allocator),
	}
	if use16 {
		img.h16 = make([]u16, n, context.temp_allocator)
	}
	consts := [4]u16{0, 1, 32768, 65535}
	kv := consts[fuzz_rng_int(gen, 0, 3)]
	for y in 0 ..< h {
		for x in 0 ..< w {
			idx := y * w + x
			v16: u16
			switch pattern {
			case 0:
				v16 = kv
			case 1:
				den := max(1, w + h - 2)
				t := f32(x + y) / f32(den)
				v16 = u16(clamp(int(t * 65535.0 + 0.5), 0, 65535))
			case 2:
				v16 = u16(fuzz_rng_int(gen, 0, 65535))
			case 3:
				v16 = 65535 if ((x + y) % 2 == 0) else 0
			case 4:
				v16 = 65535 if fuzz_rng_bool(gen) else 0
			case:
				v16 = 0 if ((x / 2 + y / 2) % 2 == 0) else 65535
			}
			if use16 {
				img.h16[idx] = v16
			}
			v8 := u8(v16 >> 8)
			off := idx * 4
			img.rgba[off] = v8
			img.rgba[off + 1] = v8
			img.rgba[off + 2] = v8
			img.rgba[off + 3] = 255
		}
	}
	if use16 {
		return hm.save_image_png16(path, img)
	}
	return hm.save_image_png(path, img)
}

@(private)
fuzz_write_cm :: proc(
	gen: rand.Generator,
	path: string,
	w, h, kind: int,
) -> bool {
	n := w * h
	img := hm.ImageRGBA{
		width = w,
		height = h,
		pixel_bytes = 4,
		rgba = make([]u8, n * 4, context.temp_allocator),
	}
	pcount := fuzz_rng_int(gen, 1, 6)
	pal := [6][4]u8{}
	alpha_vals := [4]u8{255, 255, 255, 128}
	for i in 0 ..< pcount {
		pal[i] = [4]u8 {
			u8(fuzz_rng_int(gen, 0, 255)),
			u8(fuzz_rng_int(gen, 0, 255)),
			u8(fuzz_rng_int(gen, 0, 255)),
			alpha_vals[fuzz_rng_int(gen, 0, 3)],
		}
	}
	for idx in 0 ..< n {
		c := pal[fuzz_rng_int(gen, 0, pcount - 1)]
		switch kind {
		case 1:
			c[3] = alpha_vals[fuzz_rng_int(gen, 0, 3)]
		case 2:
			c = [4]u8 {
				u8(fuzz_rng_int(gen, 0, 255)),
				u8(fuzz_rng_int(gen, 0, 255)),
				u8(fuzz_rng_int(gen, 0, 255)),
				255,
			}
		case 3:
			if fuzz_rng_bool(gen) {
				c = pal[0]
			} else {
				c = pal[pcount - 1]
			}
		}
		off := idx * 4
		img.rgba[off] = c[0]
		img.rgba[off + 1] = c[1]
		img.rgba[off + 2] = c[2]
		img.rgba[off + 3] = c[3]
	}
	return hm.save_image_png(path, img)
}

@(private)
fuzz_write_colourset_valid :: proc(gen: rand.Generator, path: string) -> int {
	counts := [9]int{1, 2, 3, 4, 8, 16, 32, 63, 64}
	count := counts[fuzz_rng_int(gen, 0, len(counts) - 1)]
	fmt_mode := fuzz_rng_int(gen, 0, 2)
	b := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< count {
		if fuzz_rng_int(gen, 0, 99) < 10 {
			strings.write_string(&b, "\r\n")
		}
		if fuzz_rng_int(gen, 0, 99) < 10 {
			fmt.sbprintf(&b, "DIV:Group%d\r\n", fuzz_rng_int(gen, 0, 3))
		}
		r := fuzz_rng_f32(gen)
		g := fuzz_rng_f32(gen)
		bl := fuzz_rng_f32(gen)
		a := fuzz_rng_f32(gen)
		use_int := fmt_mode == 1 || (fmt_mode == 2 && fuzz_rng_bool(gen))
		if use_int {
			ir := min(255, int(r * 256))
			ig := min(255, int(g * 256))
			ib := min(255, int(bl * 256))
			ia := min(255, int(a * 256))
			fmt.sbprintf(&b, "%d %d %d %d\r\n", ir, ig, ib, ia)
		} else {
			fmt.sbprintf(&b, "%.4f %.4f %.4f %.4f\r\n", r, g, bl, a)
		}
	}
	fuzz_write_text(path, strings.to_string(b))
	return count
}

// fuzz_write_colourset_bad writes malformed variant `variant` to `path` and
// returns a rough colour count for the case log.
@(private)
fuzz_write_colourset_bad :: proc(gen: rand.Generator, path: string, variant: int) -> int {
	switch variant {
	case 0: // empty file
		fuzz_write_text(path, "")
		return 0
	case 1: // only DIV headers and blank lines
		fuzz_write_text(path, "DIV:Standard\r\n\r\nDIV: Bold\r\n")
		return 0
	case 2: // 65 colours (over the 64 limit)
		b := strings.builder_make(context.temp_allocator)
		for i in 0 ..< 65 {
			fmt.sbprintf(&b, "0.500000 0.250000 0.125000 1.000000\r\n")
		}
		fuzz_write_text(path, strings.to_string(b))
		return 65
	case 3: // unparseable text only
		fuzz_write_text(path, "hello world foo bar\r\n1 2\r\nnanana\r\n#comment\r\n")
		return 0
	case 4: // NaN/Inf mixed with valid lines
		fuzz_write_text(
			path,
			"0.1 0.2 0.3 1.0\r\nnan 0.5 0.5 1\r\n0.2 inf 0.3 1.0\r\n0.4 -inf 0.6 1\r\n0.7 0.8 0.9 1.0\r\n",
		)
		return 5
	case 5: // negative / out-of-range values
		fuzz_write_text(path, "-0.5 2.0 0.3 1.0\r\n-1 -1 -1 -1\r\n")
		return 2
	case 6: // too few fields per line
		fuzz_write_text(path, "0.1 0.2 0.3\r\n0.5 0.5\r\n")
		return 0
	case 7: // binary garbage
		bytes := make([]u8, 96, context.temp_allocator)
		for i in 0 ..< len(bytes) {
			bytes[i] = u8(fuzz_rng_int(gen, 0, 255))
		}
		fuzz_write_bytes(path, bytes)
		return -1
	case 8: // missing file
		os.remove(path)
		return 0
	case 9: // 65 colours with DIV headers + blanks
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "DIV:Base\r\n\r\n")
		for i in 0 ..< 33 {
			fmt.sbprintf(&b, "10 20 30 255\r\n")
		}
		strings.write_string(&b, "DIV:Extra\r\n")
		for i in 0 ..< 32 {
			fmt.sbprintf(&b, "0.4 0.5 0.6 1.0\r\n")
		}
		fuzz_write_text(path, strings.to_string(b))
		return 65
	case: // 10: non-finite values only
		fuzz_write_text(
			path,
			"nan nan nan nan\r\ninf -inf 0 1\r\nNaN NaN NaN NaN\r\n",
		)
		return 3
	}
}

// ---------------------------------------------------------------------------
// case construction
// ---------------------------------------------------------------------------

@(private)
fuzz_dim_pick :: proc(gen: rand.Generator, max_size: int) -> (int, int) {
	DIMS := [22][2]int{
		{1, 1}, {1, 2}, {2, 1}, {3, 1}, {1, 3}, {2, 2}, {3, 3}, {4, 4},
		{5, 7}, {7, 5}, {8, 8}, {11, 13}, {13, 11}, {16, 16}, {15, 9},
		{17, 13}, {24, 18}, {31, 17}, {32, 32}, {33, 31}, {45, 29}, {48, 48},
	}
	if fuzz_rng_int(gen, 0, 3) == 0 {
		return fuzz_rng_int(gen, 1, max_size), fuzz_rng_int(gen, 1, max_size)
	}
	d := DIMS[fuzz_rng_int(gen, 0, len(DIMS) - 1)]
	return clamp(d[0], 1, max_size), clamp(d[1], 1, max_size)
}

@(private)
fuzz_apply_bad_path :: proc(gen: rand.Generator, c: ^Fuzz_Case, o: ^Gen_Opts, dir: string) {
	v := fuzz_rng_int(gen, 0, 11)
	c.path_kind = v
	c.expect = .Expect_Error
	switch v {
	case 0:
		o.hm_path = fuzz_join(dir, "missing_hm.png")
	case 1:
		o.hm_path = dir
	case 2:
		o.hm_path = fuzz_join(dir, "bad.bin")
	case 3:
		o.hm_path = fuzz_join(dir, "empty.png")
	case 4:
		o.cm_path = fuzz_join(dir, "missing_cm.png")
	case 5:
		o.cm_path = fuzz_join(dir, "bad.bin")
	case 6:
		o.cm_path = ""
	case 7:
		o.cs_path = fuzz_join(dir, "missing_cs.txt")
	case 8:
		o.out_path = fuzz_join(dir, "outdir")
		c.out_is_dir = true
	case 9:
		o.out_path = ""
	case 10:
		o.out_path = fuzz_join(fuzz_join(fuzz_join(dir, "sub"), "deep"), "x.bls")
	case:
		o.hm_path = ""
	}
}

@(private)
fuzz_apply_bad_settings :: proc(gen: rand.Generator, c: ^Fuzz_Case, o: ^Gen_Opts, dir: string) {
	mut := fuzz_rng_int(gen, 0, 7)
	c.setting_kind = mut
	switch mut {
	case 0: // negative target dims
		o.target_w = -fuzz_rng_int(gen, 1, 64)
		if fuzz_rng_bool(gen) {
			o.target_l = -fuzz_rng_int(gen, 1, 64)
		}
		c.expect = .Expect_Error
	case 1: // oversized target dims (above the MAX_PIXELS guard)
		pick := fuzz_rng_int(gen, 0, 2)
		if pick == 0 {
			o.target_w, o.target_l = 2000, 2000
		} else if pick == 1 {
			o.target_w, o.target_l = 100000, 20
		} else {
			o.target_w, o.target_l = 2, 2000000
		}
		c.expect = .Expect_Error
	case 2: // absurd max_z: with gapfill off a flat/constant map stays a
		// single tower (valid); with towers the brick-count guard rejects.
		o.max_z = fuzz_rng_int(gen, 1000000000, 2000000000)
		c.expect = .Either
	case 3: // out-of-domain step (0 / negative / huge)
		steps := [4]int{-3, 0, 1 << 20, -1000}
		o.step = steps[fuzz_rng_int(gen, 0, 3)]
		c.expect = .Either
	case 4: // out-of-domain ModTer knobs (must clamp, not crash)
		msizes := [4]int{-4, 7, 0, 1000}
		mgran := [4]int{-8, 7, 0, 100}
		msmooth := [4]int{-5, 25, 999, -1}
		o.modter_size = msizes[fuzz_rng_int(gen, 0, 3)]
		o.modter_gran = mgran[fuzz_rng_int(gen, 0, 3)]
		o.modter_smooth = msmooth[fuzz_rng_int(gen, 0, 3)]
		c.expect = .Either
	case 5: // out-of-domain flora density / biome id
		o.flora = true
		o.flora_density = 0 if fuzz_rng_bool(gen) else 200
		themes := [4]int{hm.BIOME_COUNT, hm.BIOME_COUNT + 50, -7, 9999}
		o.theme = themes[fuzz_rng_int(gen, 0, 3)]
		c.expect = .Either
	case 6: // print name that would break the brick line (modter only)
		bad_names := [7]string{
			"bad name",
			"bad\"quote",
			"tab\tname",
			"line\nbreak",
			" lead",
			"trail ",
			"\x01ctrl",
		}
		o.print_name = bad_names[fuzz_rng_int(gen, 0, len(bad_names) - 1)]
		o.preset = .ModTerLayered if fuzz_rng_bool(gen) else .ModTerFull
		c.expect = .Expect_Error
	case: // extreme numeric fields
		blids := [4]int{-2147483648, 9007199254740992, -999999999999, 0}
		o.bl_id = blids[fuzz_rng_int(gen, 0, 3)]
		o.max_z = 0
		o.step = 15
		o.optimize = true
		o.ground = true
		o.gapfill = true
		c.expect = .Either
	}
	_ = dir
}

@(private)
fuzz_case_desc :: proc(c: ^Fuzz_Case) -> string {
	o := c.o
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(
		&b,
		"iter=%d seed=%d kind=%s preset=%s out='%s' hm=%dx%d cm=%dx%d hm_pattern=%d hm16=%v cm_pattern=%d cs_kind=%d cs_count=%d path_kind=%d setting_kind=%d target=%dx%d z=%d step=%d ground=%v gapfill=%v optimize=%v owner=%v flora=%v density=%d theme=%d gran=%d modter_size=%d smooth=%d wedges=%v print='%s' blid=%d",
		c.iter,
		c.seed,
		fuzz_kind_name(c.kind),
		fuzz_preset_name(o.preset),
		o.out_path,
		c.w,
		c.h,
		c.cm_w,
		c.cm_h,
		c.hm_kind,
		c.hm_16,
		c.cm_kind,
		c.cs_kind,
		c.cs_count,
		c.path_kind,
		c.setting_kind,
		o.target_w,
		o.target_l,
		o.max_z,
		o.step,
		o.ground,
		o.gapfill,
		o.optimize,
		o.write_owner,
		o.flora,
		o.flora_density,
		o.theme,
		o.modter_gran,
		o.modter_size,
		o.modter_smooth,
		o.modter_wedges,
		o.print_name,
		o.bl_id,
	)
	return strings.to_string(b)
}

@(private)
fuzz_build_case :: proc(
	gen: rand.Generator,
	iter: int,
	case_seed: u64,
	dir: string,
	max_size: int,
) -> Fuzz_Case {
	c := Fuzz_Case{
		iter = iter,
		seed = case_seed,
		cs_kind = -1,
		path_kind = -1,
		setting_kind = -1,
	}
	roll := fuzz_rng_int(gen, 0, 99)
	if roll < 58 {
		c.kind = .Valid
		c.expect = .Expect_Ok
	} else if roll < 74 {
		c.kind = .Invalid_Settings
		c.expect = .Either
	} else if roll < 89 {
		c.kind = .Malformed_Colorset
		c.expect = .Either
	} else {
		c.kind = .Malformed_Path
		c.expect = .Expect_Error
	}
	c.w, c.h = fuzz_dim_pick(gen, max_size)
	if fuzz_rng_int(gen, 0, 99) < 65 {
		c.cm_w, c.cm_h = c.w, c.h
	} else {
		c.cm_w, c.cm_h = fuzz_dim_pick(gen, max_size)
	}
	c.hm_kind = fuzz_rng_int(gen, 0, 5)
	c.hm_16 = fuzz_rng_int(gen, 0, 3) == 0
	c.cm_kind = fuzz_rng_int(gen, 0, 3)

	o := default_opts()
	o.hm_path = fuzz_join(dir, "hm.png")
	o.cm_path = fuzz_join(dir, "cm.png")
	o.cs_path = fuzz_join(dir, "cs.txt")
	o.out_path = fuzz_join(dir, "out.bls")
	o.target_w = 0
	o.target_l = 0
	if c.kind == .Valid && fuzz_rng_int(gen, 0, 99) < 12 {
		o.target_w = fuzz_rng_int(gen, 1, min(max_size, 24))
		o.target_l = fuzz_rng_int(gen, 1, min(max_size, 24))
	}
	zvals := [8]int{0, 1, 7, 15, 30, 60, 90, 120}
	o.max_z = zvals[fuzz_rng_int(gen, 0, len(zvals) - 1)]
	if (c.w > 12 || c.h > 12) && o.max_z > 60 {
		o.max_z = 60
	}
	svals := [7]int{1, 1, 1, 2, 3, 5, 15}
	o.step = svals[fuzz_rng_int(gen, 0, len(svals) - 1)]
	o.ground = fuzz_rng_int(gen, 0, 99) < 40
	o.gapfill = fuzz_rng_int(gen, 0, 99) < 70
	o.optimize = fuzz_rng_int(gen, 0, 99) < 35
	o.write_owner = fuzz_rng_bool(gen)
	o.flora_density = fuzz_rng_int(gen, 1, 100)
	o.theme = fuzz_rng_int(gen, 0, hm.BIOME_COUNT - 1)
	blids := [5]int{0, 1, 999999, -5, 1234567890}
	o.bl_id = blids[fuzz_rng_int(gen, 0, len(blids) - 1)]
	o.preset = hm.Brick_Preset(fuzz_rng_int(gen, 0, 4))
	msizes := hm.ModTer_Sizes
	o.modter_size = msizes[fuzz_rng_int(gen, 0, len(msizes) - 1)]
	o.modter_gran = msizes[fuzz_rng_int(gen, 0, len(msizes) - 1)]
	o.modter_smooth = fuzz_rng_int(gen, 0, hm.MODTER_SMOOTH_MAX)
	o.modter_wedges = fuzz_rng_int(gen, 0, 99) < 80
	// Flora is by far the most expensive stage (~70ms per call even on a
	// tiny map), so keep it frequent enough to cover every branch while
	// bounding the per-call work: tiny maps only, and ModTer flora at the
	// finest granularity (large cells multiply the foliage area).
	area := c.w * c.h
	want_flora := fuzz_rng_int(gen, 0, 99) < 4
	if want_flora {
		if o.preset == .ModTerLayered || o.preset == .ModTerFull {
			if area > 36 {
				want_flora = false
			} else {
				o.modter_size = 4
				o.modter_gran = 4
			}
		} else if area > 150 {
			want_flora = false
		}
	}
	o.flora = want_flora
	names := [7]string{
		"",
		"Letters/-space",
		"ModTer/ground",
		"Test/Print",
		"Deg°print",
		"A/B-c_123",
		"Letters/space",
	}
	o.print_name = names[fuzz_rng_int(gen, 0, len(names) - 1)]

	// Write the image inputs (paths may be overridden below).
	_ = fuzz_write_hm(gen, o.hm_path, c.w, c.h, c.hm_kind, c.hm_16)
	_ = fuzz_write_cm(gen, o.cm_path, c.cm_w, c.cm_h, c.cm_kind)

	switch c.kind {
	case .Valid:
		c.cs_count = fuzz_write_colourset_valid(gen, o.cs_path)
	case .Malformed_Colorset:
		c.cs_kind = fuzz_rng_int(gen, 0, 10)
		c.cs_count = fuzz_write_colourset_bad(gen, o.cs_path, c.cs_kind)
		switch c.cs_kind {
		case 4, 5, 7:
			c.expect = .Either
		case:
			c.expect = .Expect_Error
		}
	case .Malformed_Path:
		fuzz_apply_bad_path(gen, &c, &o, dir)
	case .Invalid_Settings:
		fuzz_apply_bad_settings(gen, &c, &o, dir)
	case .Make:
		// make cases are built by fuzz_build_make_case
	}
	c.o = o
	c.desc = fuzz_case_desc(&c)
	return c
}

@(private)
fuzz_build_make_case :: proc(
	gen: rand.Generator,
	iter: int,
	case_seed: u64,
	dir: string,
) -> Fuzz_Case {
	c := Fuzz_Case{
		iter = iter,
		seed = case_seed,
		kind = .Make,
		expect = .Expect_Ok,
		cs_kind = -1,
		path_kind = -1,
		setting_kind = -1,
	}
	o := default_opts()
	o.hm_path = ""
	o.cm_path = ""
	o.cs_path = fuzz_join(dir, "fcs.txt")
	o.out_path = fuzz_join(dir, "out.bls")
	o.target_w = 0
	o.target_l = 0
	proc_sizes := [4]int{16, 17, 24, 32}
	o.proc_size = proc_sizes[fuzz_rng_int(gen, 0, 3)]
	o.proc_seed = fuzz_rng_int(gen, -1000, 1000000)
	o.theme = fuzz_rng_int(gen, 0, hm.BIOME_COUNT - 1)
	o.proc_scale = fuzz_rng_int(gen, 1, 8)
	o.proc_octaves = fuzz_rng_int(gen, 1, 8)
	o.proc_erosion = fuzz_rng_int(gen, 0, 20)
	o.proc_sea = fuzz_rng_int(gen, 0, 100)
	o.preset = hm.Brick_Preset(fuzz_rng_int(gen, 0, 4))
	zvals := [4]int{0, 15, 30, 60}
	o.max_z = zvals[fuzz_rng_int(gen, 0, 3)]
	o.step = 1 if fuzz_rng_bool(gen) else 3
	o.ground = fuzz_rng_int(gen, 0, 99) < 40
	o.gapfill = fuzz_rng_int(gen, 0, 99) < 70
	o.optimize = fuzz_rng_int(gen, 0, 99) < 35
	o.write_owner = fuzz_rng_bool(gen)
	// Keep flora out of the ModTer make cases (big cells make the scatter
	// area explode) and rare/small on classic presets.
	if o.preset == .ModTerLayered || o.preset == .ModTerFull {
		o.flora = false
	} else {
		o.flora = o.proc_size <= 24 && fuzz_rng_int(gen, 0, 99) < 12
	}
	o.flora_density = fuzz_rng_int(gen, 1, 100)
	blids := [3]int{0, 1, 999999}
	o.bl_id = blids[fuzz_rng_int(gen, 0, 2)]
	msizes := hm.ModTer_Sizes
	o.modter_size = msizes[fuzz_rng_int(gen, 0, len(msizes) - 1)]
	o.modter_gran = msizes[fuzz_rng_int(gen, 0, len(msizes) - 1)]
	o.modter_smooth = fuzz_rng_int(gen, 0, hm.MODTER_SMOOTH_MAX)
	o.modter_wedges = fuzz_rng_int(gen, 0, 99) < 80
	names := [4]string{"", "Letters/-space", "ModTer/ground", "Test/Print"}
	o.print_name = names[fuzz_rng_int(gen, 0, 3)]
	c.o = o
	c.desc = fmt.tprintf(
		"iter=%d seed=%d kind=make preset=%s proc_size=%d proc_seed=%d theme=%d scale=%d octaves=%d erosion=%d sea=%d target=%dx%d z=%d step=%d ground=%v gapfill=%v optimize=%v owner=%v flora=%v density=%d gran=%d modter_size=%d smooth=%d print='%s'",
		iter,
		case_seed,
		fuzz_preset_name(o.preset),
		o.proc_size,
		o.proc_seed,
		o.theme,
		o.proc_scale,
		o.proc_octaves,
		o.proc_erosion,
		o.proc_sea,
		o.target_w,
		o.target_l,
		o.max_z,
		o.step,
		o.ground,
		o.gapfill,
		o.optimize,
		o.write_owner,
		o.flora,
		o.flora_density,
		o.modter_gran,
		o.modter_size,
		o.modter_smooth,
		o.print_name,
	)
	return c
}

// ---------------------------------------------------------------------------
// running + judging
// ---------------------------------------------------------------------------

@(private)
fuzz_run_case :: proc(o: Gen_Opts, null_file: ^os.File) -> (status: string, ok: bool) {
	saved := fuzz_mute(null_file)
	status, ok = hm.generate(gen_params_from_opts(o))
	fuzz_unmute(saved)
	return status, ok
}

@(private)
fuzz_run_make_case :: proc(o: Gen_Opts, null_file: ^os.File) -> (status: string, ok: bool) {
	saved := fuzz_mute(null_file)
	rc := run_make(o)
	fuzz_unmute(saved)
	if rc == 0 {
		return "make ok", true
	}
	return fmt.tprintf("make failed rc=%d", rc), false
}

@(private)
fuzz_add_failure :: proc(
	fails: ^[dynamic]Failure,
	stats: ^Fuzz_Stats,
	c: ^Fuzz_Case,
	label, detail: string,
) {
	stats.failures += 1
	if len(fails) >= FUZZ_MAX_FAILURES {
		return
	}
	append(
		fails,
		Failure{
			iteration = c.iter,
			seed = c.seed,
			label = strings.clone(label),
			detail = strings.clone(detail),
			desc = strings.clone(c.desc),
		},
	)
}

@(private)
fuzz_judge_case :: proc(
	c: ^Fuzz_Case,
	status: string,
	ok: bool,
	null_file: ^os.File,
	dir: string,
	stats: ^Fuzz_Stats,
	fails: ^[dynamic]Failure,
	determinism_slot: bool,
) {
	f0 := stats.failures
	if ok {
		if c.expect == .Expect_Error {
			fuzz_add_failure(fails, stats, c, "expected clean error, got a save", status)
		}
		v_ok, why := validate_bls(c.o.out_path, c.o.write_owner)
		stats.validator_calls += 1
		if !v_ok {
			fuzz_add_failure(fails, stats, c, "malformed save", why)
		} else {
			stats.ok_saves += 1
			if c.kind != .Make {
				stats.by_preset_ok[int(c.o.preset)] += 1
			}
			if determinism_slot {
				out2 := fuzz_join(dir, "out2.bls")
				os.remove(out2)
				o2 := c.o
				o2.out_path = out2
				s2, ok2 := fuzz_run_case(o2, null_file)
				stats.determinism_checks += 1
				if !ok2 {
					fuzz_add_failure(fails, stats, c, "determinism rerun failed", s2)
				} else if !fuzz_files_equal(c.o.out_path, out2) {
					fuzz_add_failure(
						fails,
						stats,
						c,
						"non-deterministic output",
						"rerun produced different bytes",
					)
				}
				os.remove(out2)
			}
		}
		// Preserve a failing save for inspection before cleanup.
		if stats.failures > f0 && len(c.o.out_path) > 0 &&
			strings.has_prefix(c.o.out_path, dir) && !c.out_is_dir {
			if os.exists(c.o.out_path) {
				_ = fuzz_copy_file(c.o.out_path, fuzz_join(dir, fmt.tprintf("fail_%d.bls", c.iter)))
			}
		}
		// Output cleanup invariant.
		if !c.out_is_dir && len(c.o.out_path) > 0 && strings.has_prefix(c.o.out_path, dir) {
			os.remove(c.o.out_path)
			if os.exists(c.o.out_path) {
				fuzz_add_failure(fails, stats, c, "output cleanup failed", c.o.out_path)
			}
		}
	} else {
		if len(status) == 0 {
			fuzz_add_failure(fails, stats, c, "empty error status", "")
		}
		stats.clean_errors += 1
		if c.expect == .Expect_Ok {
			fuzz_add_failure(fails, stats, c, "valid case rejected", status)
		}
		// A clean error must not leave a partial output file behind.
		if !c.out_is_dir && len(c.o.out_path) > 0 && strings.has_prefix(c.o.out_path, dir) {
			if os.exists(c.o.out_path) {
				fuzz_add_failure(fails, stats, c, "partial output left on error", c.o.out_path)
			}
		}
	}
}

@(private)
fuzz_reset_out :: proc(c: ^Fuzz_Case, dir: string) {
	if c.out_is_dir {
		return
	}
	p := c.o.out_path
	if len(p) == 0 {
		return
	}
	if !strings.has_prefix(p, dir) {
		return
	}
	os.remove(p)
}

// ---------------------------------------------------------------------------
// CLI flag-parser fuzz
// ---------------------------------------------------------------------------

@(private)
fuzz_flag_cases :: proc(
	gen: rand.Generator,
	seed: u64,
	dir: string,
	null_file: ^os.File,
	cases: int,
	stats: ^Fuzz_Stats,
	fails: ^[dynamic]Failure,
) {
	nums := []string{"0", "1", "3", "-5", "7", "16", "32", "64", "1000", "-3", "notanint", "", "999999999"}
	presets := []string{"default", "mini", "minitall", "layered", "full", "modter", "bogus", ""}
	themes := []string{"0", "5", "37", "38", "-1", "grasslands", "nope", ""}
	prints := []string{"Letters/-space", "ModTer/ground", "bad name", "bad\"quote", "", "°"}
	smooths := []string{"0", "5", "20", "21", "-1", "x"}
	dens := []string{"1", "50", "100", "0", "101", "x"}
	toggles := []string{
		"--ground",
		"--no-ground",
		"--gapfill",
		"--no-gapfill",
		"--optimize",
		"--no-optimize",
		"--owner",
		"--no-owner",
		"--wedges",
		"--no-wedges",
		"--flora",
		"--no-flora",
		"--times",
	}
	junk := []string{"--bogus", "-x", "extra", "--", "", "---", "--W", "-w"}

	for i in 0 ..< cases {
		free_all(context.temp_allocator)
		case_seed := fuzz_mix_seed(seed, u64(0xF1A60000) + u64(i))
		fhm := fuzz_join(dir, "fhm.png")
		fcm := fuzz_join(dir, "fcm.png")
		fcs := fuzz_join(dir, "fcs.txt")
		fout := fuzz_join(dir, "fout.bls")
		outdir := fuzz_join(dir, "outdir")
		missing_out := fuzz_join(fuzz_join(dir, "missing_dir"), "out.bls")
		path_vals := [4]string{fhm, "no/such/file.png", dir, ""}
		out_vals := [4]string{fout, missing_out, outdir, ""}

		args := make([dynamic]string, context.temp_allocator)
		has_base := fuzz_rng_int(gen, 0, 99) < 70
		if has_base {
			append(
				&args,
				"--hm",
				fhm,
				"--cm",
				fcm,
				"--cs",
				fcs,
				"--out",
				fout,
				"--w",
				"8",
				"--l",
				"8",
			)
		}
		ntok := fuzz_rng_int(gen, 0, 5)
		for _ in 0 ..< ntok {
			roll := fuzz_rng_int(gen, 0, 99)
			if roll < 35 {
				append(&args, toggles[fuzz_rng_int(gen, 0, len(toggles) - 1)])
			} else if roll < 45 {
				append(&args, junk[fuzz_rng_int(gen, 0, len(junk) - 1)])
			} else {
				pick := fuzz_rng_int(gen, 0, 18)
				switch pick {
				case 0:
					append(&args, "--hm", path_vals[fuzz_rng_int(gen, 0, 3)])
				case 1:
					append(&args, "--cm", path_vals[fuzz_rng_int(gen, 0, 3)])
				case 2:
					append(&args, "--cs", path_vals[fuzz_rng_int(gen, 0, 3)])
				case 3:
					append(&args, "--out", out_vals[fuzz_rng_int(gen, 0, 3)])
				case 4:
					append(&args, "--w", nums[fuzz_rng_int(gen, 0, len(nums) - 1)])
				case 5:
					append(&args, "--l", nums[fuzz_rng_int(gen, 0, len(nums) - 1)])
				case 6:
					append(&args, "--z", nums[fuzz_rng_int(gen, 0, len(nums) - 1)])
				case 7:
					append(&args, "--step", nums[fuzz_rng_int(gen, 0, len(nums) - 1)])
				case 8:
					append(&args, "--blid", nums[fuzz_rng_int(gen, 0, len(nums) - 1)])
				case 9:
					append(&args, "--preset", presets[fuzz_rng_int(gen, 0, len(presets) - 1)])
				case 10:
					append(&args, "--cell", nums[fuzz_rng_int(gen, 0, len(nums) - 1)])
				case 11:
					append(&args, "--gran", nums[fuzz_rng_int(gen, 0, len(nums) - 1)])
				case 12:
					append(&args, "--smooth", smooths[fuzz_rng_int(gen, 0, len(smooths) - 1)])
				case 13:
					append(&args, "--print", prints[fuzz_rng_int(gen, 0, len(prints) - 1)])
				case 14:
					append(&args, "--theme", themes[fuzz_rng_int(gen, 0, len(themes) - 1)])
				case 15:
					append(&args, "--flora-density", dens[fuzz_rng_int(gen, 0, len(dens) - 1)])
				case 16:
					append(&args, "--size", nums[fuzz_rng_int(gen, 0, len(nums) - 1)])
				case 17:
					append(&args, "--settings", path_vals[fuzz_rng_int(gen, 0, 3)])
				case:
					append(&args, "--save-settings", path_vals[fuzz_rng_int(gen, 0, 3)])
				}
			}
		}

		os.remove(fout)
		os.remove_all(fuzz_join(dir, "missing_dir"))
		o := default_opts()
		// Keep the fallback native-size (8x8 fixture) instead of the CLI's
		// 250x250 default so a flag-stripped base case cannot accidentally
		// generate a huge map; explicit --w/--l flags still override.
		o.target_w = 0
		o.target_l = 0
		saved := fuzz_mute(null_file)
		parsed := parse_gen_flags(args[:], &o)
		fuzz_unmute(saved)
		stats.flag_cases += 1
		if !parsed {
			stats.flag_err += 1
			continue
		}
		stats.flag_ok += 1
		status, ok := fuzz_run_case(o, null_file)
		if ok {
			stats.flag_saves += 1
			v_ok, why := validate_bls(o.out_path, o.write_owner)
			stats.validator_calls += 1
			if !v_ok {
				desc := fmt.tprintf(
					"flag case %d seed=%d args=[%s]",
					i,
					case_seed,
					fuzz_join_args(args[:]),
				)
				fc := Fuzz_Case {
					iter = -1 - i,
					seed = case_seed,
					desc = desc,
				}
				fuzz_add_failure(fails, stats, &fc, "malformed save (flag fuzz)", why)
			} else {
				stats.ok_saves += 1
			}
			if strings.has_prefix(o.out_path, dir) && os.exists(o.out_path) {
				os.remove(o.out_path)
				if os.exists(o.out_path) {
					desc := fmt.tprintf("flag case %d seed=%d out=%s", i, case_seed, o.out_path)
					fc := Fuzz_Case{iter = -1 - i, seed = case_seed, desc = desc}
					fuzz_add_failure(fails, stats, &fc, "output cleanup failed (flag fuzz)", o.out_path)
				}
			}
		} else {
			stats.clean_errors += 1
			if len(status) == 0 {
				desc := fmt.tprintf("flag case %d seed=%d args=[%s]", i, case_seed, fuzz_join_args(args[:]))
				fc := Fuzz_Case{iter = -1 - i, seed = case_seed, desc = desc}
				fuzz_add_failure(fails, stats, &fc, "empty error status (flag fuzz)", "")
			}
			if strings.has_prefix(o.out_path, dir) && o.out_path != outdir && len(o.out_path) > 0 {
				if os.exists(o.out_path) {
					desc := fmt.tprintf("flag case %d seed=%d out=%s", i, case_seed, o.out_path)
					fc := Fuzz_Case{iter = -1 - i, seed = case_seed, desc = desc}
					fuzz_add_failure(
						fails,
						stats,
						&fc,
						"partial output left on error (flag fuzz)",
						o.out_path,
					)
				}
			}
		}
		os.remove_all(fuzz_join(dir, "missing_dir"))
	}
}

// ---------------------------------------------------------------------------
// malformed settings-file checks
// ---------------------------------------------------------------------------

@(private)
fuzz_settings_checks :: proc(
	dir: string,
	null_file: ^os.File,
	stats: ^Fuzz_Stats,
	fails: ^[dynamic]Failure,
) {
	gpath := fuzz_join(dir, "settings_garbage.json")
	fuzz_write_text(gpath, "{ this is not json ]]")
	opath := fuzz_join(dir, "settings_old.json")
	fuzz_write_text(opath, "{\"version\": 0, \"target_w\": 8}")
	missing := fuzz_join(dir, "settings_missing.json")
	os.remove(missing)

	bad_cases := [3]string{gpath, opath, missing}
	for p in bad_cases {
		stats.settings_checks += 1
		_, ok := load_settings_ref(p)
		if ok {
			stats.failures += 1
			if len(fails) < FUZZ_MAX_FAILURES {
				append(
					fails,
					Failure{
						iteration = -1,
						seed = 0,
						label = strings.clone("malformed settings accepted"),
						detail = strings.clone(p),
						desc = strings.clone(p),
					},
				)
			}
		}
	}

	// setup_opts must reject the garbage settings file cleanly.
	{
		args := [4]string{"--settings", gpath, "--out", fuzz_join(dir, "sout.bls")}
		saved := fuzz_mute(null_file)
		_, ok := setup_opts(args[:])
		fuzz_unmute(saved)
		stats.settings_checks += 1
		if ok {
			stats.failures += 1
			if len(fails) < FUZZ_MAX_FAILURES {
				append(
					fails,
					Failure{
						iteration = -1,
						seed = 0,
						label = strings.clone("setup_opts accepted garbage settings"),
						detail = strings.clone(gpath),
						desc = strings.clone(gpath),
					},
				)
			}
		}
	}

	// Valid JSON with out-of-domain fields: apply must clamp what it can and
	// the pipeline must cleanly reject the negative target size.
	vpath := fuzz_join(dir, "settings_weird.json")
	s := hm.Settings {
		version = hm.SETTINGS_VERSION,
		target_w = -7,
		target_l = 10,
		max_z = 30,
		step = 1,
		preset = 99,
		modter_gran = 7,
		modter_smooth = 99,
		flora = true,
		flora_density = 0,
	}
	data, jerr := json.marshal(s, {pretty = true, use_spaces = true}, context.temp_allocator)
	if jerr == nil {
		fuzz_write_bytes(vpath, data)
	} else {
		stats.failures += 1
		if len(fails) < FUZZ_MAX_FAILURES {
			append(
				fails,
				Failure{
					iteration = -1,
					seed = 0,
					label = strings.clone("harness: cannot marshal weird settings"),
					detail = fmt.tprintf("json error: %v", jerr),
					desc = strings.clone(vpath),
				},
			)
		}
	}
	{
		saved := fuzz_mute(null_file)
		o3, ok := setup_opts(
			[]string {
				"--settings",
				vpath,
				"--hm",
				fuzz_join(dir, "fhm.png"),
				"--cm",
				fuzz_join(dir, "fcm.png"),
				"--cs",
				fuzz_join(dir, "fcs.txt"),
				"--out",
				fuzz_join(dir, "sout.bls"),
			},
		)
		fuzz_unmute(saved)
		stats.settings_checks += 1
		if !ok {
			stats.failures += 1
			if len(fails) < FUZZ_MAX_FAILURES {
				append(
					fails,
					Failure{
						iteration = -1,
						seed = 0,
						label = strings.clone("weird valid settings rejected"),
						detail = strings.clone(vpath),
						desc = strings.clone(vpath),
					},
				)
			}
		} else {
			// target_w=-7 survived apply_settings_to_opts -> generate must
			// return a clean error (never panic).
			os.remove(fuzz_join(dir, "sout.bls"))
			saved2 := fuzz_mute(null_file)
			status, gok := hm.generate(gen_params_from_opts(o3))
			fuzz_unmute(saved2)
			stats.settings_checks += 1
			if gok {
				stats.failures += 1
				if len(fails) < FUZZ_MAX_FAILURES {
					append(
						fails,
						Failure{
							iteration = -1,
							seed = 0,
							label = strings.clone("negative target from settings produced a save"),
							detail = strings.clone(status),
							desc = strings.clone(vpath),
						},
					)
				}
				os.remove(fuzz_join(dir, "sout.bls"))
			} else if len(status) == 0 {
				stats.failures += 1
				if len(fails) < FUZZ_MAX_FAILURES {
					append(
						fails,
						Failure{
							iteration = -1,
							seed = 0,
							label = strings.clone("empty error status (settings)"),
							detail = strings.clone(vpath),
							desc = strings.clone(vpath),
						},
					)
				}
			}
		}
	}
}

// ---------------------------------------------------------------------------
// main fuzz driver
// ---------------------------------------------------------------------------

@(private)
fuzz_prepare_dir :: proc(cfg: Fuzz_Config) -> string {
	root := fuzz_tmp_root()
	if len(root) == 0 {
		root = "."
	}
	dir := fuzz_join(root, fmt.tprintf("hm2bls_fuzz_%d_%d", cfg.seed, cfg.skip))
	if os.exists(dir) {
		os.remove_all(dir)
	}
	if os.make_directory_all(dir) != nil {
		return ""
	}
	return dir
}

run_fuzz :: proc(cfg: Fuzz_Config) -> int {
	dir_tmp := fuzz_prepare_dir(cfg)
	if dir_tmp == "" {
		fmt.println("error: cannot create fuzz temp directory")
		return 2
	}
	dir := strings.clone(dir_tmp, context.allocator)
	defer delete(dir)

	null_file, _ := os.open(fuzz_null_device(), {.Write})
	defer if null_file != nil {
		os.close(null_file)
	}

	fails := make([dynamic]Failure)
	defer {
		for f in fails {
			delete(f.label)
			delete(f.detail)
			delete(f.desc)
		}
		delete(fails)
	}
	stats := Fuzz_Stats{}

	// Deterministic shared fixtures for the make + flag phases.
	setup_state := rand.create(u64(0xC0FFEE))
	setup_gen := rand.default_random_generator(&setup_state)
	_ = fuzz_write_colourset_valid(setup_gen, fuzz_join(dir, "fcs.txt"))
	_ = fuzz_write_hm(setup_gen, fuzz_join(dir, "fhm.png"), 8, 8, 2, false)
	_ = fuzz_write_cm(setup_gen, fuzz_join(dir, "fcm.png"), 8, 8, 2)
	_ = fuzz_write_text(
		fuzz_join(dir, "bad.bin"),
		"not a png: own text payload\r\n",
	)
	_ = fuzz_write_text(fuzz_join(dir, "empty.png"), "")
	_ = os.make_directory(fuzz_join(dir, "outdir"))

	start := time.now()

	fuzz_validator_selftest(dir, &stats, &fails)

	// ---- main random cases ----
	for i in 0 ..< cfg.iters {
		free_all(context.temp_allocator)
		iter := cfg.skip + i
		case_seed := fuzz_mix_seed(cfg.seed, u64(iter))
		rstate := rand.create(case_seed)
		gen := rand.default_random_generator(&rstate)
		c := fuzz_build_case(gen, iter, case_seed, dir, cfg.max_size)
		_ = fuzz_write_text(fuzz_join(dir, "last_case.txt"), c.desc)
		if cfg.verbose {
			fmt.printf("[fuzz] %s\n", c.desc)
		}
		fuzz_reset_out(&c, dir)
		os.remove_all(fuzz_join(dir, "sub"))
		stats.main_cases += 1
		if c.kind != .Make {
			stats.by_preset[int(c.o.preset)] += 1
		}
		t_case := time.now()
		status, ok := fuzz_run_case(c.o, null_file)
		if cfg.verbose {
			fmt.printf("  run %.1f ms -> ok=%v %s\n", time.duration_milliseconds(time.since(t_case)), ok, status)
		}
		fuzz_judge_case(
			&c,
			status,
			ok,
			null_file,
			dir,
			&stats,
			&fails,
			c.kind == .Valid && (i % 32) == 0,
		)
	}

	// ---- make-path cases (procgen + paint + generate) ----
	make_n := 0
	if cfg.iters > 0 {
		make_n = min(50, max(8, cfg.iters / 60))
	}
	for i in 0 ..< make_n {
		free_all(context.temp_allocator)
		iter := cfg.skip + cfg.iters + i
		case_seed := fuzz_mix_seed(cfg.seed ~ 0x5EED_0000, u64(iter))
		rstate := rand.create(case_seed)
		gen := rand.default_random_generator(&rstate)
		c := fuzz_build_make_case(gen, iter, case_seed, dir)
		_ = fuzz_write_text(fuzz_join(dir, "last_case.txt"), c.desc)
		if cfg.verbose {
			fmt.printf("[fuzz] %s\n", c.desc)
		}
		fuzz_reset_out(&c, dir)
		stats.make_cases += 1
		t_case := time.now()
		status, ok := fuzz_run_make_case(c.o, null_file)
		if cfg.verbose {
			fmt.printf("  run %.1f ms -> ok=%v %s\n", time.duration_milliseconds(time.since(t_case)), ok, status)
		}
		fuzz_judge_case(&c, status, ok, null_file, dir, &stats, &fails, false)
	}

	// ---- CLI flag-parser fuzz ----
	flag_n := cfg.flag_cases
	if flag_n == 0 {
		flag_n = min(150, max(20, cfg.iters / 20))
	}
	if flag_n > 0 {
		free_all(context.temp_allocator)
		fstate := rand.create(fuzz_mix_seed(cfg.seed ~ 0xF1A6_0000, 7))
		fgen := rand.default_random_generator(&fstate)
		fuzz_flag_cases(fgen, cfg.seed, dir, null_file, flag_n, &stats, &fails)
	}

	// ---- settings-file checks ----
	free_all(context.temp_allocator)
	fuzz_settings_checks(dir, null_file, &stats, &fails)

	elapsed := time.duration_seconds(time.since(start))

	fmt.printf(
		"fuzz: %d main + %d make + %d flag cases, seed %d, max size %d, %.2fs\n",
		stats.main_cases,
		stats.make_cases,
		stats.flag_cases,
		cfg.seed,
		cfg.max_size,
		elapsed,
	)
	fmt.printf(
		"  saves ok: %d  clean errors: %d  validator checks: %d  validator self-test: %d  determinism checks: %d\n",
		stats.ok_saves,
		stats.clean_errors,
		stats.validator_calls,
		stats.validator_self_checks,
		stats.determinism_checks,
	)
	fmt.printf("  presets:")
	for p in 0 ..< 5 {
		fmt.printf(
			" %s=%d/%d",
			fuzz_preset_name(hm.Brick_Preset(p)),
			stats.by_preset_ok[p],
			stats.by_preset[p],
		)
	}
	fmt.println("")
	fmt.printf(
		"  flags: parse ok=%d parse err=%d saves=%d  settings checks=%d\n",
		stats.flag_ok,
		stats.flag_err,
		stats.flag_saves,
		stats.settings_checks,
	)

	if stats.failures > 0 {
		fmt.printf("failures: %d\n", stats.failures)
		for f, i in fails {
			fmt.printf(
				"  [%d] %s (iter=%d seed=%d)\n      %s\n      case: %s\n",
				i + 1,
				f.label,
				f.iteration,
				f.seed,
				f.detail,
				f.desc,
			)
		}
		if stats.failures > len(fails) {
			fmt.printf("  ... and %d more failures\n", stats.failures - len(fails))
		}
	}

	if cfg.keep {
		fmt.printf("temp dir kept: %s\n", dir)
	} else {
		os.remove_all(dir)
		if os.exists(dir) {
			fmt.printf("FAIL: temp dir cleanup failed: %s\n", dir)
			return 1
		}
	}
	if stats.failures > 0 {
		return 1
	}
	fmt.println("result: PASS (no crashes, all saves valid, all errors clean)")
	return 0
}
