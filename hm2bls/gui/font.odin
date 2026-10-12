package gui

import "core:c"
import "core:os"
import "core:path/filepath"
import "core:strings"
import rl "vendor:raylib"

// System monospace font: the UI draws every string through it (see
// ftext/fmeasure in widgets.odin) instead of raylib's built-in atlas
// font. Lookup is dynamic — fc-match on Linux (the real user-configured
// default), %WINDIR%\Fonts candidates on Windows — with hardcoded
// fallbacks each side. Worst case ("", false): every helper falls back
// to the default raylib font, exactly as before.
mono_font_path :: proc(allocator := context.allocator) -> (string, bool) {
	when ODIN_OS == .Windows {
		windir := os.get_env("WINDIR", context.temp_allocator)
		if windir == "" {
			windir = `C:\Windows`
		}
		cands := [3]string{"consola.ttf", "cour.ttf", "lucon.ttf"}
		for c in cands {
			p, _ := filepath.join({windir, "Fonts", c}, allocator)
			if os.exists(p) {
				return p, true
			}
		}
		return "", false
	} else {
		// The system default, whatever the user configured.
		cmd := []string{"fc-match", "monospace", "--format=%{file}\\n"}
		state, out, _, err := os.process_exec(os.Process_Desc{command = cmd}, context.temp_allocator)
		if err == nil && state.exit_code == 0 {
			if sel := strings.trim_space(string(out)); len(sel) > 0 && os.exists(sel) {
				return strings.clone(sel, allocator), true
			}
		}
		cands := [5]string{
			"/usr/share/fonts/noto/NotoSansMono-Regular.ttf",
			"/usr/share/fonts/TTF/DejaVuSansMono.ttf",
			"/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
			"/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf",
			"/usr/share/fonts/gnu-free/FreeMono.otf",
		}
		for c in cands {
			if os.exists(c) {
				return strings.clone(c, allocator), true
			}
		}
		return "", false
	}
}

// Raster height in px: drawn at FT_SIZE (16); 2x keeps it crisp.
// Codepoints: printable ASCII + Latin-1 (typed paths) + the UI's
// punctuation (· — …).
MONO_RASTER :: 32

load_mono_font :: proc() -> (rl.Font, bool) {
	path, ok := mono_font_path(context.temp_allocator)
	if !ok {
		return {}, false
	}
	cp := make([dynamic]rune, context.temp_allocator)
	for i in 32 ..= 126 {
		append(&cp, rune(i))
	}
	for i in 160 ..= 255 {
		append(&cp, rune(i))
	}
	append(&cp, rune(0x2014), rune(0x2026))
	cs := strings.clone_to_cstring(path, context.temp_allocator)
	f := rl.LoadFontEx(cs, MONO_RASTER, raw_data(cp), c.int(len(cp)))
	if f.texture.id == 0 || f.glyphCount == 0 {
		return {}, false
	}
	rl.SetTextureFilter(f.texture, .BILINEAR)
	return f, true
}
