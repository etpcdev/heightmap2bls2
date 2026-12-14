package gui

import rl "vendor:raylib"

// ---------------------------------------------------------------------------
// Hover tooltips (overlay only; never consumes input)
// ---------------------------------------------------------------------------
// Every control registers a short description with tip_rect(ui, rect, text)
// (or through an optional widget `tip` argument). Registration is cheap and
// allocation-free: the hovered text is copied into fixed-size buffers, and
// only one tooltip can be pending per frame. The tooltip appears after the
// pointer rests on the same rect for TIP_DELAY_SECS, follows the cursor
// clamped to the window, and is drawn at the very end of the frame so it
// sits above every panel, popup and modal.
//
// Suppression: ui.tip_blocked is set for background panels while a modal or
// a popup menu is open (so no stale tooltip appears behind/through them).
// Modal panels clear it on their own widget pass, so controls inside the
// Help/Update/colorset/ramp/curve editors still get tooltips. While a popup
// menu is open the whole tooltip layer is suppressed (menus draw their own
// list on top).

TIP_DELAY_SECS :: 0.40 // 400 ms hover delay
TIP_MAX_CHARS  :: 320
TIP_MAX_LINES  :: 8
TIP_WRAP_W     :: 360
TIP_PAD_X      :: 8
TIP_PAD_Y      :: 6
TIP_LINE_H     :: 18
TIP_CURSOR_DX  :: 14
TIP_CURSOR_DY  :: 18
TIP_MARGIN     :: 6

// Tip_Hover is the persistent hover identity + timer (across frames).
Tip_Hover :: struct {
	active: bool,
	text:   [TIP_MAX_CHARS]u8,
	len:    int,
	rect:   Rect,
	start:  f64,
	shown:  bool,
}

Tip_Candidate :: struct {
	set:   bool,
	rect:  Rect,
	text:  [TIP_MAX_CHARS]u8,
	len:   int,
	mouse: rl.Vector2,
}

Tip_State :: struct {
	cand:  Tip_Candidate,
	hover: Tip_Hover,
}

_tip: Tip_State

tip_copy :: proc(dst: ^[TIP_MAX_CHARS]u8, text: string) -> int {
	n := min(len(text), TIP_MAX_CHARS - 1)
	// Never cut a UTF-8 sequence in half (all shipped tips are ASCII, but
	// biome/theme names could carry non-ASCII later).
	for n > 0 && n < len(text) && (u8(text[n]) & 0xC0) == 0x80 {
		n -= 1
	}
	for i in 0 ..< n {
		dst[i] = text[i]
	}
	return n
}

tip_hover_clear :: proc(h: ^Tip_Hover) {
	h.active = false
	h.len = 0
	h.shown = false
}

// tip_hover_update advances one hover-timer step. Pure so the delay logic is
// headless-testable: returns true once the same rect+text has been hovered
// for `delay` seconds. Any change (or a cleared candidate) restarts the timer.
tip_hover_update :: proc(
	h: ^Tip_Hover,
	text: string,
	rect: Rect,
	now, delay: f64,
) -> bool {
	if len(text) == 0 {
		tip_hover_clear(h)
		return false
	}
	n := min(len(text), TIP_MAX_CHARS - 1)
	for n > 0 && n < len(text) && (u8(text[n]) & 0xC0) == 0x80 {
		n -= 1
	}
	same := h.active && h.len == n && h.rect == rect
	if same {
		for i in 0 ..< n {
			if h.text[i] != text[i] {
				same = false
				break
			}
		}
	}
	if !same {
		h.active = true
		h.len = tip_copy(&h.text, text)
		h.rect = rect
		h.start = now
		h.shown = false
	}
	if !h.shown && now - h.start >= delay {
		h.shown = true
	}
	return h.shown
}

// tip_place puts the tooltip near the cursor and clamps it inside the window
// with a small margin. Pure so the clamping is testable without a window.
tip_place :: proc(
	mouse_x, mouse_y: f32,
	w, h: int,
	screen_w, screen_h: int,
	margin := TIP_MARGIN,
) -> (
	x, y: int,
) {
	lim_x := max(margin, screen_w - w - margin)
	lim_y := max(margin, screen_h - h - margin)
	x = clamp(int(mouse_x) + TIP_CURSOR_DX, margin, lim_x)
	y = clamp(int(mouse_y) + TIP_CURSOR_DY, margin, lim_y)
	// A tooltip wider/taller than the screen anchors at the margin so its
	// left/top edge is always readable.
	if w > screen_w - 2 * margin {
		x = margin
	}
	if h > screen_h - 2 * margin {
		y = margin
	}
	return
}

tip_begin :: proc() {
	_tip.cand.set = false
	_tip.cand.len = 0
}

// tip_rect registers a tooltip for one control rect. It checks the pointer
// (and the active scroll clip); no heap allocation and no input effects.
tip_rect :: proc(ui: ^UI, r: Rect, text: string) {
	if ui == nil || ui.tip_blocked || len(text) == 0 {
		return
	}
	if !point_in(ui.mouse_pos, r) {
		return
	}
	if ui.clip_on {
		if !ui_live(ui, r) || !point_in(ui.mouse_pos, ui.clip) {
			return
		}
	}
	_tip.cand.set = true
	_tip.cand.rect = r
	_tip.cand.mouse = ui.mouse_pos
	_tip.cand.len = tip_copy(&_tip.cand.text, text)
}

// tip_wrap splits text into at most TIP_MAX_LINES line ranges [start, end)
// that fit max_w pixels. Word boundaries are preferred; overlong words are
// hard-broken. Returns the number of lines.
tip_wrap :: proc(text: string, max_w: int) -> (lines: [TIP_MAX_LINES][2]int, n: int) {
	rest := 0
	for rest < len(text) && n < TIP_MAX_LINES {
		// Skip leading spaces on continuation lines.
		for rest < len(text) && text[rest] == ' ' {
			rest += 1
		}
		if rest >= len(text) {
			break
		}
		remain := text[rest:]
		if measure_slice(remain) <= max_w {
			lines[n] = {rest, len(text)}
			n += 1
			break
		}
		// Longest prefix that fits (at least one byte).
		cut := rest + 1
		for cut < len(text) && measure_slice(text[rest:cut + 1]) <= max_w {
			cut += 1
		}
		// Prefer breaking at the last space in the fitting prefix: brk is
		// the position just after that space.
		brk := cut
		for brk > rest && text[brk - 1] != ' ' {
			brk -= 1
		}
		if brk > rest {
			lines[n] = {rest, brk - 1}
			rest = brk
		} else {
			lines[n] = {rest, cut}
			rest = cut
		}
		n += 1
	}
	return
}

tip_draw_box :: proc(text: string, mouse: rl.Vector2) {
	lines, n := tip_wrap(text, TIP_WRAP_W)
	if n == 0 {
		return
	}
	max_line_w := 0
	for i in 0 ..< n {
		a, b := lines[i][0], lines[i][1]
		w := measure_slice(text[a:b])
		if w > max_line_w {
			max_line_w = w
		}
	}
	box_w := max_line_w + TIP_PAD_X * 2
	box_h := n * TIP_LINE_H + TIP_PAD_Y * 2
	sw := int(rl.GetScreenWidth())
	sh := int(rl.GetScreenHeight())
	x, y := tip_place(mouse.x, mouse.y, box_w, box_h, sw, sh)
	// Soft drop shadow keeps the hint readable over bright previews.
	draw_rect(Rect{x = x + 2, y = y + 2, w = box_w, h = box_h}, rl.Color{0, 0, 0, 150})
	box := Rect{x = x, y = y, w = box_w, h = box_h}
	draw_rect(box, rl.Color{30, 32, 39, 252})
	draw_rect_outline(box, col_accent)
	for i in 0 ..< n {
		a, b := lines[i][0], lines[i][1]
		draw_label(text[a:b], x + TIP_PAD_X, y + TIP_PAD_Y + i * TIP_LINE_H, col_white)
	}
}

// tip_end finalizes the frame: updates the delay timer from this frame's
// candidate and draws the tooltip last (on top of everything). `suppress`
// hides the tooltip and resets the hover (used while a popup menu is open).
tip_end :: proc(suppress: bool) {
	if suppress || !_tip.cand.set {
		tip_hover_clear(&_tip.hover)
		return
	}
	text := string(_tip.cand.text[:_tip.cand.len])
	now := rl.GetTime()
	if !tip_hover_update(&_tip.hover, text, _tip.cand.rect, now, TIP_DELAY_SECS) {
		return
	}
	tip_draw_box(text, _tip.cand.mouse)
}

// tip_state_reset drops all tooltip state (tests / app teardown).
tip_state_reset :: proc() {
	_tip = {}
}
