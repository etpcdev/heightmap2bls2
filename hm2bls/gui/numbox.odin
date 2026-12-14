package gui

import "core:fmt"

// ---------------------------------------------------------------------------
// Numeric edit state (int_box caret editing)
// ---------------------------------------------------------------------------
//
// The old int_box appended digits to the value and popped with backspace:
// no caret, no insertion, no way back to a middle digit. Editing now runs
// on a draft string owned by this state, so the caret can sit anywhere.
//
// Every proc that touches Num_Edit is pure (no raylib, no I/O): the widget
// glue in widgets.odin feeds key presses in and reads the draft out, and
// the same procs are exercised headlessly by the test harness.

// Longest accepted number: 9 digits (the old widget's cap, which keeps
// bricks ids, seeds and map sizes inside int without overflow).
NUM_MAX_DIGITS :: 9

// Largest value the draft can hold (9 nines): stepping saturates here so
// the fixed draft buffer can never overflow.
NUM_MAX_VALUE :: 999_999_999

// Draft buffer: 9 digits + a leading '-' + the terminating spare slot.
NUM_DRAFT_CAP :: NUM_MAX_DIGITS + 1

// Num_Edit is one numeric editing session. Focus is unique in this UI, so
// exactly one session is live at a time (see the file-scope _num below).
Num_Edit :: struct {
	active:   bool,
	id:       int, // widget id owning the session
	buf:      [NUM_DRAFT_CAP]u8,
	len:      int,
	caret:    int, // insertion point, 0..len
	at_focus: int, // value when the session began (Esc restores it)
}

// num_text views the draft as a string slice (no allocation).
num_text :: proc(st: ^Num_Edit) -> []u8 {
	return st.buf[:st.len]
}

// num_digits counts the digit characters (the sign does not count against
// NUM_MAX_DIGITS).
num_digits :: proc(st: ^Num_Edit) -> int {
	n := 0
	for i in 0 ..< st.len {
		if st.buf[i] >= '0' && st.buf[i] <= '9' {
			n += 1
		}
	}
	return n
}

// num_value parses the draft. Empty or bare '-' reads 0; overflow saturates
// at 9 digits because inserts are capped (no wrap-around surprises).
num_value :: proc(st: ^Num_Edit) -> int {
	i := 0
	neg := false
	if st.len > 0 && st.buf[0] == '-' {
		neg = true
		i = 1
	}
	v := 0
	for ; i < st.len; i += 1 {
		d := st.buf[i]
		if d < '0' || d > '9' {
			continue
		}
		v = v * 10 + int(d - '0')
	}
	return -v if neg else v
}

// num_begin starts a session for value, caret at the end (a bare focus, as
// when Tab lands on the box).
num_begin :: proc(st: ^Num_Edit, id: int, value: int) {
	st.active = true
	st.id = id
	st.at_focus = value
	s := fmt.bprintf(st.buf[:], "%d", value)
	st.len = len(s)
	if st.len > NUM_DRAFT_CAP {
		st.len = NUM_DRAFT_CAP
	}
	st.caret = st.len
}

// num_set_value rewrites the draft from a value, caret at the end (used by
// Up/Down stepping and by Enter's commit+clamp). Values saturate at the
// 9-digit cap so the draft buffer can never overflow.
num_set_value :: proc(st: ^Num_Edit, value: int) {
	v := value
	if v > NUM_MAX_VALUE {
		v = NUM_MAX_VALUE
	}
	if v < -NUM_MAX_VALUE {
		v = -NUM_MAX_VALUE
	}
	s := fmt.bprintf(st.buf[:], "%d", v)
	st.len = len(s)
	if st.len > NUM_DRAFT_CAP {
		st.len = NUM_DRAFT_CAP
	}
	st.caret = st.len
}

// num_move moves the caret by delta, clamped to the draft ends.
num_move :: proc(st: ^Num_Edit, delta: int) {
	st.caret += delta
	if st.caret < 0 {
		st.caret = 0
	}
	if st.caret > st.len {
		st.caret = st.len
	}
}

// num_insert inserts one character at the caret. Digits always fit while
// under NUM_MAX_DIGITS; '-' is accepted only when the field's range allows
// negatives and prefixes the draft (a sign is only meaningful at its head).
num_insert :: proc(st: ^Num_Edit, ch: u8, allow_neg: bool) -> bool {
	if ch == '-' {
		if !allow_neg || st.len >= NUM_DRAFT_CAP {
			return false
		}
		if st.len > 0 && st.buf[0] == '-' {
			return false
		}
		for i := st.len; i > 0; i -= 1 {
			st.buf[i] = st.buf[i - 1]
		}
		st.buf[0] = '-'
		st.len += 1
		// a caret inside the draft stays on its character; one at the head
		// lands right after the sign
		st.caret += 1
		return true
	}
	if ch < '0' || ch > '9' {
		return false
	}
	if num_digits(st) >= NUM_MAX_DIGITS || st.len >= NUM_DRAFT_CAP {
		return false
	}
	// Typing into a lone "0" (or "-0") replaces it: no leading-zero pile-up
	// when a fresh box is focused and the user just types a number.
	if st.len == 1 && st.buf[0] == '0' {
		st.buf[0] = ch
		st.caret = 1
		return true
	}
	if st.len == 2 && st.buf[0] == '-' && st.buf[1] == '0' && st.caret == 2 {
		st.buf[1] = ch
		st.caret = 2
		return true
	}
	for i := st.len; i > st.caret; i -= 1 {
		st.buf[i] = st.buf[i - 1]
	}
	st.buf[st.caret] = ch
	st.len += 1
	st.caret += 1
	return true
}

// num_backspace deletes the character left of the caret.
num_backspace :: proc(st: ^Num_Edit) -> bool {
	if st.caret <= 0 || st.len == 0 {
		return false
	}
	for i := st.caret - 1; i < st.len - 1; i += 1 {
		st.buf[i] = st.buf[i + 1]
	}
	st.len -= 1
	st.caret -= 1
	return true
}

// num_delete deletes the character right of the caret.
num_delete :: proc(st: ^Num_Edit) -> bool {
	if st.caret >= st.len {
		return false
	}
	for i := st.caret; i < st.len - 1; i += 1 {
		st.buf[i] = st.buf[i + 1]
	}
	st.len -= 1
	return true
}

// num_step adds delta to the draft's value, clamped when the field has a
// known range (Up/Down stepping). Returns true when the value moved.
num_step :: proc(st: ^Num_Edit, delta: int, lo, hi: int, has_range: bool) -> bool {
	before := num_value(st)
	v := before + delta
	if has_range {
		lo2, hi2 := lo, hi
		if hi2 < lo2 {
			lo2, hi2 = hi2, lo2
		}
		if v < lo2 {
			v = lo2
		}
		if v > hi2 {
			v = hi2
		}
	}
	if v == before {
		// Still rebuild the draft: a clamped step at the end must leave the
		// text readable (e.g. "999" at the cap stays "999", not "1000").
		num_set_value(st, v)
		return false
	}
	num_set_value(st, v)
	return true
}

// num_commit returns the draft as a value, clamped when the range is known.
num_commit :: proc(st: ^Num_Edit, lo, hi: int, has_range: bool) -> int {
	v := num_value(st)
	if has_range {
		lo2, hi2 := lo, hi
		if hi2 < lo2 {
			lo2, hi2 = hi2, lo2
		}
		if v < lo2 {
			v = lo2
		}
		if v > hi2 {
			v = hi2
		}
	}
	return v
}

// num_caret_for_offset picks the insertion point nearest a click at pixel
// offset x. prefix[i] is the width of the draft's first i characters, so
// prefix has len+1 entries; the boundary nearest x wins (ties go left).
num_caret_for_offset :: proc(prefix: []int, x: int) -> int {
	if len(prefix) == 0 {
		return 0
	}
	best := 0
	best_d := abs(x - prefix[0])
	for i in 1 ..< len(prefix) {
		d := abs(x - prefix[i])
		if d < best_d {
			best = i
			best_d = d
		}
	}
	return best
}

// num_typed_range resolves the effective clamp range for a value typed into
// an int_box. clamp_typed = true keeps the widget's declared [lo, hi];
// clamp_typed = false detaches the typed value from the slider track: the
// value stays free above 0 (0 = Auto stays reachable) and is bounded only by
// the draft's 9-digit cap, so a slider whose track is 16..1000 still accepts
// 5000 and lets the pipeline guards explain it. The slider beside the box
// keeps clamping its thumb to the declared range either way.
num_typed_range :: proc(lo, hi: int, has_range, clamp_typed: bool) -> (int, int, bool) {
	if !clamp_typed {
		return 0, NUM_MAX_VALUE, true
	}
	return lo, hi, has_range
}

// num_is_neg_range reports whether a field's range admits negatives (the
// only case where a typed '-' is accepted).
num_is_neg_range :: proc(lo: int, has_range: bool) -> bool {
	return has_range && lo < 0
}

// num_filter_digits copies the digits of s into dst (clipboard paste into a
// numeric box: "1 024" -> "1024", a leading '-' is kept when allowed).
num_filter_digits :: proc(dst: []u8, s: string, allow_neg: bool) -> int {
	n := 0
	for i in 0 ..< len(s) {
		if n >= len(dst) {
			break
		}
		ch := s[i]
		if ch == '-' && allow_neg && n == 0 {
			dst[n] = ch
			n += 1
			continue
		}
		if ch >= '0' && ch <= '9' {
			dst[n] = ch
			n += 1
		}
	}
	return n
}
