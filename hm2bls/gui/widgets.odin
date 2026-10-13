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
col_ok           :: rl.Color{110, 220, 120, 255}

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

draw_label :: proc(text: string, x, y: int, color := col_text) {
	c_text := strings.clone_to_cstring(text, context.temp_allocator)
	ftext(c_text, x, y, color)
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
button :: proc(ui: ^UI, r: Rect, text: string, hovered_bg := col_field_bg, text_color := col_text) -> bool {
	hover := point_in(ui.mouse_pos, r) && ui_live(ui, r)
	bg := hovered_bg
	if hover {
		bg = col_accent_hover
	}
	draw_rect(r, bg)
	draw_rect_outline(r, col_border)
	draw_text_centred(r, text, text_color)
	return hover && ui.mouse_released
}

// checkbox draws a 16x16 box with a label to its right; toggles value on click.
checkbox :: proc(ui: ^UI, r: Rect, label: string, value: ^bool) {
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

	if click {
		value^ = !value^
	}
}

// text_box: editable string field.
//  - id: unique widget id used for focus tracking
//  - cursor: caret position (in bytes; ASCII paths), persisted by the caller
// returns true if the text was edited this frame.
text_box :: proc(ui: ^UI, id: int, r: Rect, text: ^string, cursor: ^int) -> bool {
	pad_x := 4
	inner_w := r.w - 2 * pad_x

	edited := false

	// focus on click
	if ui.mouse_clicked && point_in(ui.mouse_pos, r) && ui_live(ui, r) {
		ui.focus = id
		cursor^ = len(text^)
	}

	if ui.focus == id {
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
	}
	draw_rect(r, bg)
	draw_rect_outline(r, border)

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

// int_box: integer field. Digits append (capped at 9 digits), backspace pops.
// returns true if the value changed this frame.
int_box :: proc(ui: ^UI, id: int, r: Rect, value: ^int) -> bool {
	pad_x := 4
	inner_w := r.w - 2 * pad_x

	if ui.mouse_clicked && point_in(ui.mouse_pos, r) && ui_live(ui, r) {
		ui.focus = id
	}

	changed := false

	if ui.focus == id {
		for code := rl.GetCharPressed(); code != 0; code = rl.GetCharPressed() {
			if code >= '0' && code <= '9' && abs(value^) < 100_000_000 {
				value^ = value^ * 10 + int(code - '0')
				changed = true
			}
		}
		if rl.IsKeyPressed(rl.KeyboardKey.BACKSPACE) {
			value^ /= 10
			changed = true
		}
	}

	bg := col_field_bg
	border := col_border
	if ui.focus == id {
		border = col_field_focus
	}
	draw_rect(r, bg)
	draw_rect_outline(r, border)

	text := fmt.tprintf("%d", value^)
	if len(text) > 0 {
		c_text := strings.clone_to_cstring(text, context.temp_allocator)
		if fmeasure(c_text) > inner_w {
			if len(text) > 3 {
				text = strings.concatenate({"…", text[len(text)-3:]}, context.temp_allocator)
			}
		}
	}
	c_final := strings.clone_to_cstring(text, context.temp_allocator)
	ftext(c_final, r.x + pad_x, r.y + (r.h - 16) / 2, col_text)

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
slider_int :: proc(ui: ^UI, id: int, r: Rect, value: ^int, min, max: int, disabled: bool) -> bool {
	if !ui.mouse_down {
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
slider_num_row :: proc(
	ui: ^UI,
	label: string,
	value: ^int,
	last_manual: ^int,
	id: int,
	row: Rect,
	min, max: int,
	allow_auto: bool,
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
	if int_box(ui, id, box, value) {
		changed = true
		if allow_auto && value^ != 0 {
			last_manual^ = value^
		}
	}

	return changed
}
