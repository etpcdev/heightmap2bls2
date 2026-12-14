package gui

import "core:c"
import "core:fmt"
import "core:math"
import "core:strings"
import "core:unicode/utf8"
import rl "vendor:raylib"

// ---------------------------------------------------------------------------
// Basic types
// ---------------------------------------------------------------------------

Rect :: struct {
	x: int,
	y: int,
	w: int,
	h: int,
}

// UI is the per-frame immediate-mode context shared by all widgets.
UI :: struct {
	focus:          int, // id of the focused widget (0 = none)
	mouse_pos:      rl.Vector2,
	mouse_down:     bool,
	mouse_clicked:  bool,
	mouse_released: bool,
	font:           rl.Font, // system monospace (loaded once; see font.odin)
	font_ok:        bool, // false = fall back to raylib's default font
	clip_on:        bool, // scroll-clip active: widgets outside clip ignore mouse
	clip:           Rect, // live region (screen coords) while clip_on
	modal:          bool, // a modal (Help) owns the keyboard this frame
	// Tooltip registration gate: background panels run with this set while
	// a modal/popup owns input so no stale hint appears behind it; modal
	// widget passes clear it so their own controls get tooltips.
	tip_blocked:    bool,
	// Tab navigation: every numeric box registers its id in draw order, so
	// Tab/Shift+Tab walk the panel in the order the eye reads it (see
	// int_box + tab_nav in gui.odin). Fixed capacity: no per-frame alloc.
	nav_ids:        [96]int,
	nav_len:        int,
}

// ui_nav_register records a focusable numeric widget for Tab navigation.
// Duplicates are skipped: a slider row and its number box share an id, and
// registering once per id keeps Tab from stalling on the pair.
ui_nav_register :: proc(ui: ^UI, id: int) {
	if id == 0 {
		return
	}
	for i in 0 ..< ui.nav_len {
		if ui.nav_ids[i] == id {
			return
		}
	}
	if ui.nav_len >= len(ui.nav_ids) {
		return
	}
	ui.nav_ids[ui.nav_len] = id
	ui.nav_len += 1
}

// ui_live reports whether a widget rect may take mouse input (always
// true unless the scroll clip is on and the rect misses it entirely;
// drawing still happens — the scissor handles visibility).
ui_live :: proc(ui: ^UI, r: Rect) -> bool {
	if !ui.clip_on {
		return true
	}
	return r.x < ui.clip.x + ui.clip.w && r.x + r.w > ui.clip.x &&
		r.y < ui.clip.y + ui.clip.h && r.y + r.h > ui.clip.y
}

// UI text metrics: everything draws at one size with one spacing so
// widgets, centring and truncation all agree. The per-frame font is
// published here (file scope, like _slider_drag_id): frame() sets it
// from the loaded system monospace, and every draw/measure helper reads
// it, so no call site needs threading. Unset = raylib default font.
_label_font:    rl.Font
_label_font_ok: bool

FT_SIZE    :: 16
FT_SPACING :: 1

ui_use_font :: proc(font: rl.Font, ok: bool) {
	_label_font = font
	_label_font_ok = ok
}

// ftext draws one line with the frame font (default-font fallback).
ftext :: proc(ctext: cstring, x, y: int, color: rl.Color) {
	if _label_font_ok {
		rl.DrawTextEx(_label_font, ctext, rl.Vector2{f32(x), f32(y)}, f32(FT_SIZE), f32(FT_SPACING), color)
	} else {
		rl.DrawText(ctext, c.int(x), c.int(y), FT_SIZE, color)
	}
}

// fmeasure is the matching width in px (layouts must use this, never
// raw MeasureText, or centring/truncation disagree with the draw).
fmeasure :: proc(ctext: cstring) -> int {
	if _label_font_ok {
		return int(rl.MeasureTextEx(_label_font, ctext, f32(FT_SIZE), f32(FT_SPACING)).x)
	}
	return int(rl.MeasureText(ctext, FT_SIZE))
}

// Theme --------------------------------------------------------------------

col_bg           :: rl.Color{24, 25, 29, 255}
col_panel        :: rl.Color{33, 35, 41, 255}
col_border       :: rl.Color{55, 58, 66, 255}
col_field_bg     :: rl.Color{21, 22, 26, 255}
col_field_focus  :: rl.Color{70, 130, 230, 255}
col_text         :: rl.Color{214, 217, 224, 255}
col_text_dim     :: rl.Color{120, 123, 132, 255}
col_accent       :: rl.Color{60, 120, 220, 255}
col_accent_hover :: rl.Color{80, 140, 240, 255}
col_white        :: rl.Color{255, 255, 255, 255}
col_warn         :: rl.Color{255, 170, 60, 255}
col_danger       :: rl.Color{255, 90, 90, 255}
col_danger_hover :: rl.Color{255, 120, 120, 255}
col_ok           :: rl.Color{110, 220, 120, 255}
// Contextual button colours: ready/positive (Generate) and inert/disabled.
col_go           :: rl.Color{50, 150, 85, 255}
col_go_hover     :: rl.Color{65, 180, 105, 255}
col_disabled     :: rl.Color{44, 46, 52, 255}
// Keyboard focus ring: amber, so the Tab position is readable next to the
// blue hover/active accent (requirement: focus distinct from hover).
col_focus_ring   :: rl.Color{250, 200, 70, 255}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

new_ui :: proc() -> UI {
	pos := rl.GetMousePosition()
	return UI {
		mouse_pos = pos,
		mouse_down = rl.IsMouseButtonDown(rl.MouseButton.LEFT),
		mouse_clicked = rl.IsMouseButtonPressed(rl.MouseButton.LEFT),
		mouse_released = rl.IsMouseButtonReleased(rl.MouseButton.LEFT),
	}
}

// Call at the start of each frame: any click clears text focus before
// widgets get a chance to claim it.
steal_focus :: proc(ui: ^UI) {
	if ui.mouse_clicked {
		ui.focus = 0
	}
}

point_in :: proc(p: rl.Vector2, r: Rect) -> bool {
	px := int(math.floor(p.x))
	py := int(math.floor(p.y))
	return px >= r.x && px < r.x + r.w && py >= r.y && py < r.y + r.h
}

draw_rect :: proc(r: Rect, color: rl.Color) {
	rl.DrawRectangle(c.int(r.x), c.int(r.y), c.int(r.w), c.int(r.h), color)
}

draw_rect_outline :: proc(r: Rect, color: rl.Color) {
	rl.DrawRectangleLines(c.int(r.x), c.int(r.y), c.int(r.w), c.int(r.h), color)
}

// draw_focus_ring marks the keyboard-focused field with an amber outline
// just outside its border: colour alone tells focus (amber) apart from
// hover (blue border) and active/selected (blue fill).
draw_focus_ring :: proc(r: Rect) {
	rl.DrawRectangleLines(c.int(r.x) - 1, c.int(r.y) - 1, c.int(r.w) + 2, c.int(r.h) + 2, col_focus_ring)
}

// measure_slice is fmeasure for a string slice (temp cstring, no leak).
measure_slice :: proc(s: string) -> int {
	if len(s) == 0 {
		return 0
	}
	return fmeasure(strings.clone_to_cstring(s, context.temp_allocator))
}

// ---------------------------------------------------------------------------
// Destructive-action arming (two-press confirm)
// ---------------------------------------------------------------------------

// How long an armed destructive button stays armed (seconds).
ARM_SECS :: 5.0

// Arm_State is the caller-owned two-press state for destructive buttons.
// The first press arms (the label gains a '?'), a second press inside
// ARM_SECS acts, and a click anywhere else disarms (arm_update).
Arm_State :: struct {
	id:   int, // armed widget id (0 = none armed)
	t:    f64, // rl.GetTime() at the arming press
	rect: Rect, // the armed button, so an outside click can disarm it
}

// arm_update disarms on a click outside the armed button. Call once per
// frame before the buttons are drawn.
arm_update :: proc(ui: ^UI, arm: ^Arm_State) {
	if arm.id == 0 {
		return
	}
	if rl.GetTime() - arm.t > ARM_SECS {
		arm.id = 0
		return
	}
	if ui.mouse_clicked && !point_in(ui.mouse_pos, arm.rect) {
		arm.id = 0
	}
}

// arm_button is a destructive button that needs two presses: the first
// arms it (red, armed_label like "Clear?"), the second within ARM_SECS
// returns true. Never loses data on a single press.
arm_button :: proc(ui: ^UI, arm: ^Arm_State, id: int, r: Rect, label, armed_label: string, tip := "") -> bool {
	hover := point_in(ui.mouse_pos, r) && ui_live(ui, r)
	armed := arm.id == id
	bg := col_field_bg
	fg := col_text
	if armed {
		bg = col_danger
		fg = col_white
	}
	if hover {
		bg = col_danger_hover if armed else col_accent_hover
	}
	draw_rect(r, bg)
	draw_rect_outline(r, col_border)
	draw_text_centred(r, armed_label if armed else label, fg)
	tip_rect(ui, r, tip)
	if hover && ui.mouse_released {
		if armed {
			arm.id = 0
			return true
		}
		arm.id = id
		arm.t = rl.GetTime()
		arm.rect = r
	}
	return false
}

draw_label :: proc(text: string, x, y: int, color := col_text) {
	c_text := strings.clone_to_cstring(text, context.temp_allocator)
	ftext(c_text, x, y, color)
}

// draw_label_fit draws one line truncated with "..." so it never leaves its
// column (long hints/status text would otherwise overrun into the previews).
draw_label_fit :: proc(text: string, x, y, max_w: int, color := col_text) {
	if max_w <= 0 {
		return
	}
	s := text
	if measure_slice(s) > max_w {
		cut := len(s)
		for cut > 0 && measure_slice(s[:cut]) + measure_slice("...") > max_w {
			cut -= 1
		}
		s = strings.concatenate({s[:cut], "..."}, context.temp_allocator)
	}
	draw_label(s, x, y, color)
}

// draw_text_centred draws text vertically+horizontally centered inside r.
draw_text_centred :: proc(r: Rect, text: string, color: rl.Color) {
	c_text := strings.clone_to_cstring(text, context.temp_allocator)
	w := fmeasure(c_text)
	ftext(c_text, r.x + (r.w - w) / 2, r.y + (r.h - 16) / 2, color)
}

// ---------------------------------------------------------------------------
// Widgets
// ---------------------------------------------------------------------------

// button returns true the frame the mouse is released inside it.
// hovered_bg is the resting background (name kept from the original
// signature); hover_bg is the tint under the pointer, so contextual
// colours (green Generate, red Cancel) keep their identity on hover.
button :: proc(
	ui: ^UI,
	r: Rect,
	text: string,
	hovered_bg := col_field_bg,
	text_color := col_text,
	hover_bg := col_accent_hover,
	tip := "",
) -> bool {
	hover := point_in(ui.mouse_pos, r) && ui_live(ui, r)
	bg := hovered_bg
	if hover {
		bg = hover_bg
	}
	draw_rect(r, bg)
	draw_rect_outline(r, col_border)
	draw_text_centred(r, text, text_color)
	tip_rect(ui, r, tip)
	return hover && ui.mouse_released
}

// checkbox draws a 16x16 box with a label to its right; toggles value on click.
checkbox :: proc(ui: ^UI, r: Rect, label: string, value: ^bool, tip := "") {
	box := Rect{x = r.x, y = r.y, w = 16, h = 16}
	hover := point_in(ui.mouse_pos, box) && ui_live(ui, r)
	click := hover && ui.mouse_released

	bg := col_field_bg
	border := col_border
	if hover {
		border = col_accent
	}
	if value^ {
		bg = col_accent
	}
	draw_rect(box, bg)
	draw_rect_outline(box, border)
	draw_label(label, r.x + 22, r.y)
	tip_rect(ui, r, tip)

	if click {
		value^ = !value^
	}
}

// text_box: editable string field.
//  - id: unique widget id used for focus tracking
//  - cursor: caret position (in bytes; ASCII paths), persisted by the caller
// returns true if the text was edited this frame.
text_box :: proc(ui: ^UI, id: int, r: Rect, text: ^string, cursor: ^int, tip := "") -> bool {
	pad_x := 4
	tip_rect(ui, r, tip)
	inner_w := r.w - 2 * pad_x

	edited := false

	// focus on click
	if ui.mouse_clicked && point_in(ui.mouse_pos, r) && ui_live(ui, r) {
		ui.focus = id
		cursor^ = len(text^)
	}

	if ui.focus == id && !ui.modal {
		// navigation
		if rl.IsKeyPressed(rl.KeyboardKey.HOME) {
			cursor^ = 0
		}
		if rl.IsKeyPressed(rl.KeyboardKey.END) {
			cursor^ = len(text^)
		}
		if rl.IsKeyPressed(rl.KeyboardKey.LEFT) {
			if cursor^ > 0 {
				cursor^ -= 1
			}
		}
		if rl.IsKeyPressed(rl.KeyboardKey.RIGHT) {
			if cursor^ < len(text^) {
				cursor^ += 1
			}
		}
		// Esc releases the box (the value already lives in the string, so
		// nothing to restore; frame() lets the key reach here while a box
		// is focused and keeps it away from the editor/dropdown chain).
		if rl.IsKeyPressed(rl.KeyboardKey.ESCAPE) {
			ui.focus = 0
		}

		// backspace / delete
		if rl.IsKeyPressed(rl.KeyboardKey.BACKSPACE) && cursor^ > 0 {
			text^ = strings.concatenate({text^[ : cursor^-1], text^[cursor^:]}, context.allocator)
			cursor^ -= 1
			edited = true
		}
		if rl.IsKeyPressed(rl.KeyboardKey.DELETE) && cursor^ < len(text^) {
			text^ = strings.concatenate({text^[ : cursor^], text^[cursor^+1:]}, context.allocator)
			edited = true
		}

		// printable characters
		for char := rl.GetCharPressed(); char != 0; char = rl.GetCharPressed() {
			if char < 32 {
				continue
			}
			buf, n := utf8.encode_rune(char)
			ch := string(buf[:n])
			text^ = strings.concatenate({text^[ : cursor^], ch, text^[cursor^:]}, context.allocator)
			cursor^ += n
			edited = true
		}

		// ctrl+v pastes the clipboard at the caret (handy for file paths)
		ctrl := rl.IsKeyDown(rl.KeyboardKey.LEFT_CONTROL) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_CONTROL)
		if ctrl && rl.IsKeyPressed(rl.KeyboardKey.V) {
			clip := rl.GetClipboardText()
			if clip != nil && len(string(clip)) > 0 {
				pasted := strings.clone(string(clip), context.temp_allocator)
				text^ = strings.concatenate({text^[ : cursor^], pasted, text^[cursor^:]}, context.allocator)
				cursor^ += len(pasted)
				edited = true
			}
		}
	}

	// clamp cursor
	if cursor^ < 0 {
		cursor^ = 0
	}
	if cursor^ > len(text^) {
		cursor^ = len(text^)
	}

	// draw
	bg := col_field_bg
	border := col_border
	if ui.focus == id {
		border = col_field_focus
	} else if point_in(ui.mouse_pos, r) && ui_live(ui, r) {
		border = col_accent
	}
	draw_rect(r, bg)
	draw_rect_outline(r, border)
	if ui.focus == id {
		draw_focus_ring(r)
	}

	// clip to visible width: show the tail (where the caret usually is)
	start := 0
	for len(text^[start:]) > 0 {
		vis := strings.clone_to_cstring(text^[start:], context.temp_allocator)
		if fmeasure(vis) <= inner_w {
			break
		}
		start += 1
	}
	if start > 0 && cursor^ < start {
		// keep caret visible: shift back to it
		start = cursor^
	}
	vis_all := strings.clone_to_cstring(text^[start:], context.temp_allocator)
	// Clip text (and caret) to the box: long paths must not overdraw the
	// browse button or neighbouring rows.
	rl.BeginScissorMode(c.int(r.x + 1), c.int(r.y + 1), c.int(r.w - 2), c.int(r.h - 2))
	ftext(vis_all, r.x + pad_x, r.y + (r.h - 16) / 2, col_text)

	// blinking caret
	if ui.focus == id && int(rl.GetTime() * 4) % 2 == 0 {
		caret_part := strings.clone_to_cstring(text^[start:cursor^], context.temp_allocator)
		caret_x := r.x + pad_x + fmeasure(caret_part)
		rl.DrawRectangle(c.int(caret_x), c.int(r.y + 4), 1, c.int(r.h - 8), col_field_focus)
	}
	rl.EndScissorMode()
	// Restore an enclosing scroll clip (raylib has no scissor stack:
	// without this the panel clip would stay off for every row below
	// the first text box).
	if ui.clip_on {
		rl.BeginScissorMode(c.int(ui.clip.x), c.int(ui.clip.y), c.int(ui.clip.w), c.int(ui.clip.h))
	}

	return edited
}

// One numeric edit session at a time (focus is unique), owned here like
// _slider_drag_id so no call site has to thread state through.
_num: Num_Edit

// num_cancel_session drops a numeric edit session without committing it.
// The colourset editor calls it when its modal closes: its boxes stop being
// drawn, so a stale draft must never commit under a later session (int_box
// commits when a session loses focus and its box still draws).
num_cancel_session :: proc() {
	_num.active = false
	_num.id = 0
}

// int_box: integer field with caret editing.
//  - Clicking places the caret at the clicked character (fmeasure prefix
//    widths), Tab focus lands with the caret at the end and types straight
//    into the draft ("type-immediately").
//  - Digits insert at the caret, Backspace/Delete remove around it,
//    Left/Right/Home/End move it, Up/Down step the value (clamped when the
//    caller passes a range), Enter commits + clamps, Esc restores the value
//    the session started from.
//  - lo/hi/has_range are optional: typed values stay authoritative (a
//    neighbouring slider just clamps its thumb), only Enter/unfocus clamps.
//  - clamp_typed = false detaches the TYPED value from that range: any value
//    from 0 up is kept (0 stays reachable as the Auto value), bounded only by
//    the draft's 9-digit cap. The slider next to it still clamps its thumb to
//    [lo, hi], and the pipeline guards (MAX_PIXELS / MAX_BRICKS) explain an
//    oversized value instead of a silent clamp eating it. Used for Width,
//    Length and Max height; Step stays clamped.
// Returns true if the value changed this frame.
int_box :: proc(
	ui: ^UI,
	id: int,
	r: Rect,
	value: ^int,
	lo := 0,
	hi := 0,
	has_range := false,
	clamp_typed := true,
	tip := "",
) -> bool {
	tip_rect(ui, r, tip)
	// Effective range for the typed value (see clamp_typed above).
	lo2, hi2, has_range2 := num_typed_range(lo, hi, has_range, clamp_typed)
	pad_x := 4
	inner_w := r.w - 2 * pad_x
	allow_neg := num_is_neg_range(lo2, has_range2)
	ui_nav_register(ui, id)

	// A session that lost focus (Tab, click elsewhere, dropdown) commits
	// here: its box still draws every frame, so the commit always lands.
	if _num.active && _num.id == id && ui.focus != id {
		value^ = num_commit(&_num, lo2, hi2, has_range2)
		_num.active = false
	}

	changed := false
	hover := point_in(ui.mouse_pos, r) && ui_live(ui, r)

	if ui.mouse_clicked && hover {
		if !(_num.active && _num.id == id) {
			num_begin(&_num, id, value^)
		}
		ui.focus = id
		// caret at the character boundary nearest the click
		prefix: [NUM_DRAFT_CAP + 1]int
		for i in 0 ..= _num.len {
			prefix[i] = measure_slice(string(_num.buf[:i]))
		}
		click_x := int(ui.mouse_pos.x) - (r.x + pad_x)
		_num.caret = num_caret_for_offset(prefix[:_num.len + 1], click_x)
	}

	// Focus by Tab (or a widget stealing it back) starts the session right
	// away, so typing lands immediately: no second click needed.
	if ui.focus == id && !(_num.active && _num.id == id) {
		num_begin(&_num, id, value^)
	}

	// A modal (Help) owns the keyboard: the box keeps its draft and caret
	// visible but receives no keys while it is up.
	if ui.focus == id && !ui.modal {
		edit := false

		if rl.IsKeyPressed(rl.KeyboardKey.LEFT) {
			num_move(&_num, -1)
		}
		if rl.IsKeyPressed(rl.KeyboardKey.RIGHT) {
			num_move(&_num, 1)
		}
		if rl.IsKeyPressed(rl.KeyboardKey.HOME) {
			num_move(&_num, -_num.len)
		}
		if rl.IsKeyPressed(rl.KeyboardKey.END) {
			_num.caret = _num.len
		}
		if rl.IsKeyPressed(rl.KeyboardKey.BACKSPACE) {
			edit = num_backspace(&_num) || edit
		}
		if rl.IsKeyPressed(rl.KeyboardKey.DELETE) {
			edit = num_delete(&_num) || edit
		}
		if rl.IsKeyPressed(rl.KeyboardKey.UP) {
			edit = num_step(&_num, 1, lo2, hi2, has_range2) || edit
		}
		if rl.IsKeyPressed(rl.KeyboardKey.DOWN) {
			edit = num_step(&_num, -1, lo2, hi2, has_range2) || edit
		}

		// printable characters: digits only (a leading '-' when allowed)
		for code := rl.GetCharPressed(); code != 0; code = rl.GetCharPressed() {
			if code < 32 || code > 127 {
				continue
			}
			edit = num_insert(&_num, u8(code), allow_neg) || edit
		}

		// Ctrl+V pastes the clipboard's digits at the caret
		ctrl := rl.IsKeyDown(rl.KeyboardKey.LEFT_CONTROL) || rl.IsKeyDown(rl.KeyboardKey.RIGHT_CONTROL)
		if ctrl && rl.IsKeyPressed(rl.KeyboardKey.V) {
			clip := rl.GetClipboardText()
			if clip != nil {
				digits: [NUM_DRAFT_CAP]u8
				n := num_filter_digits(digits[:], string(clip), allow_neg)
				for i in 0 ..< n {
					edit = num_insert(&_num, digits[i], allow_neg) || edit
				}
			}
		}

		if rl.IsKeyPressed(rl.KeyboardKey.ENTER) || rl.IsKeyPressed(rl.KeyboardKey.KP_ENTER) {
			// commit + clamp, then keep the box focused with the clamped text
			nv := num_commit(&_num, lo2, hi2, has_range2)
			num_set_value(&_num, nv)
			edit = false
			if nv != value^ {
				value^ = nv
				changed = true
			}
		} else if rl.IsKeyPressed(rl.KeyboardKey.ESCAPE) {
			// cancel: back to the value the session started from
			restored := _num.at_focus
			_num.active = false
			ui.focus = 0
			if restored != value^ {
				value^ = restored
				changed = true
			}
		}

		if edit {
			nv := num_value(&_num)
			if nv != value^ {
				value^ = nv
				changed = true
			}
		}
	}

	// draw
	bg := col_field_bg
	border := col_border
	if ui.focus == id {
		border = col_field_focus
	} else if hover {
		border = col_accent
	}
	draw_rect(r, bg)
	draw_rect_outline(r, border)
	if ui.focus == id {
		draw_focus_ring(r)
	}

	editing := ui.focus == id && _num.active && _num.id == id
	text: string
	if editing {
		text = string(_num.buf[:_num.len])
	} else {
		text = fmt.tprintf("%d", value^)
	}

	// Visible window: start far enough right that the caret (or the tail,
	// when not editing) fits inside the box. Long paths/ids truncate from
	// the left, which is where the noise is.
	start := 0
	if editing {
		for start < _num.caret && measure_slice(text[start:_num.caret]) > inner_w {
			start += 1
		}
	} else {
		for start < len(text) && measure_slice(text[start:]) > inner_w {
			start += 1
		}
	}
	vis := text[start:]

	rl.BeginScissorMode(c.int(r.x + 1), c.int(r.y + 1), c.int(r.w - 2), c.int(r.h - 2))
	draw_label(vis, r.x + pad_x, r.y + (r.h - 16) / 2, col_text)
	if editing {
		// static caret (no blink: it reads as a text cursor, never a flash)
		caret_x := r.x + pad_x + measure_slice(text[start:_num.caret])
		rl.DrawRectangle(c.int(caret_x), c.int(r.y + 4), 1, c.int(r.h - 8), col_text)
	}
	rl.EndScissorMode()
	// restore an enclosing scroll clip (raylib has no scissor stack)
	if ui.clip_on {
		rl.BeginScissorMode(c.int(ui.clip.x), c.int(ui.clip.y), c.int(ui.clip.w), c.int(ui.clip.h))
	}

	return changed
}

// ---------------------------------------------------------------------------
// Sliders
// ---------------------------------------------------------------------------

// Slider thumb width in px.
SLIDER_THUMB_W :: 10

// Slider drag state: one drag at a time. Keyed by widget id, separate from
// keyboard focus so a slider and its int_box can share an id without the box
// click starting a drag.
_slider_drag_id: int

// slider_int: horizontal slider bound to value, clamped to [min, max].
// Returns true if the value changed this frame. Dragging works across frames:
// a click inside the track starts the drag, mouse release ends it.
// The int_box next to it stays authoritative: typed values (even out of range)
// are kept, the thumb just clamps for display.
slider_int :: proc(ui: ^UI, id: int, r: Rect, value: ^int, min, max: int, disabled: bool, tip := "") -> bool {
	tip_rect(ui, r, tip)
	// A modal (Help, the colourset editor) suppresses drag bookkeeping in the
	// panels behind it: the modal's own pass restores the real mouse state and
	// must keep its drag across frames (the panels would otherwise clear it
	// every frame).
	if !ui.mouse_down && !ui.modal {
		_slider_drag_id = 0
	}

	lo, hi := min, max
	if hi < lo {
		lo, hi = hi, lo
	}
	span := hi - lo
	if span <= 0 {
		span = 1
	}

	// thumb position from the clamped value
	cv := value^
	if cv < lo {
		cv = lo
	}
	if cv > hi {
		cv = hi
	}
	pct := f32(cv - lo) / f32(span)

	changed := false
	if !disabled {
		if ui.mouse_clicked && point_in(ui.mouse_pos, r) && ui_live(ui, r) {
			_slider_drag_id = id
		}
		if ui.mouse_down && _slider_drag_id == id {
			thumb_w := SLIDER_THUMB_W
			track_span := r.w - thumb_w
			t := f32(0)
			if track_span > 0 {
				t = (ui.mouse_pos.x - f32(r.x) - f32(thumb_w) / 2) / f32(track_span)
			}
			if t < 0 {
				t = 0
			}
			if t > 1 {
				t = 1
			}
			nv := lo + int(math.round(t * f32(span)))
			if nv != value^ {
				value^ = nv
				changed = true
			}
			pct = t
		}
	}

	// draw
	track_bg := col_field_bg
	fill := col_accent
	thumb_col := col_white
	border := col_border
	if disabled {
		fill = col_border
		thumb_col = col_text_dim
	}
	draw_rect(r, track_bg)
	thumb_w := SLIDER_THUMB_W
	fill_w := int(pct * f32(r.w - thumb_w)) + thumb_w / 2
	if fill_w > r.w {
		fill_w = r.w
	}
	if fill_w > 0 {
		rl.DrawRectangle(c.int(r.x), c.int(r.y), c.int(fill_w), c.int(r.h), fill)
	}
	tx := r.x + int(pct * f32(r.w - thumb_w))
	rl.DrawRectangle(c.int(tx), c.int(r.y), c.int(thumb_w), c.int(r.h), thumb_col)
	draw_rect_outline(r, border)

	return changed
}

// slider_num_row: label above, then [optional Auto checkbox | slider | int_box].
// allow_auto derives auto from value == 0: checking Auto stores the manual
// value in last_manual and zeroes it, unchecking restores. Typing in the box
// overrides freely (typing 0 checks Auto, typing digits while Auto clears it).
// clamp_typed is forwarded to int_box: false frees the typed value from the
// slider track (the thumb still clamps, the value does not).
slider_num_row :: proc(
	ui: ^UI,
	label: string,
	value: ^int,
	last_manual: ^int,
	id: int,
	row: Rect,
	min, max: int,
	allow_auto: bool,
	clamp_typed := true,
	tip := "",
	auto_tip := "",
) -> bool {
	draw_label(label, row.x, row.y - 18, col_text_dim)
	x := row.x
	changed := false

	if allow_auto {
		auto := value^ == 0
		checkbox(ui, Rect{x = x, y = row.y + 4, w = 64, h = 16}, "Auto", &auto)
		if auto != (value^ == 0) {
			if auto {
				if value^ != 0 {
					last_manual^ = value^
				}
				value^ = 0
			} else {
				if last_manual^ <= 0 {
					last_manual^ = min
				}
				value^ = last_manual^
			}
			changed = true
		}
		x += 64 + 8
	}

	box_w := 64
	track := Rect{x = x, y = row.y, w = row.x + row.w - 8 - box_w - x, h = row.h}
	box := Rect{x = track.x + track.w + 8, y = row.y, w = box_w, h = row.h}

	auto_on := allow_auto && value^ == 0
	if slider_int(ui, id, track, value, min, max, auto_on) {
		changed = true
		if allow_auto && value^ != 0 {
			last_manual^ = value^
		}
	}
	if int_box(ui, id, box, value, min, max, true, clamp_typed) {
		changed = true
		if allow_auto && value^ != 0 {
			last_manual^ = value^
		}
	}
	// One description over the label + row; the Auto checkbox carries its
	// own hint when the caller distinguishes it.
	if len(tip) > 0 {
		tip_rect(ui, Rect{x = row.x, y = row.y - 18, w = row.w, h = row.h + 18}, tip)
	}
	if allow_auto && len(auto_tip) > 0 {
		tip_rect(ui, Rect{x = row.x, y = row.y + 4, w = 64, h = 16}, auto_tip)
	}

	return changed
}
