package utils

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

// Named stamp library: a stamp is a cropped selection carrying a coverage
// mask plus the exact height plane (RGBA bytes + optional 16-bit height
// truth) and colour plane (exact RGBA bytes) captured from the editor.
// Stamps persist as JSON in <presets>/stamps/<name>.json (respecting
// $HM2BLS_PRESETS_DIR via stamps_dir) with base64-encoded binary planes so
// every byte round-trips losslessly. See heightmap2bls/STAMP_LIBRARY.md.
//
// Paste semantics (stamp_paste_height / stamp_paste_colour):
// - anchor (ax, ay) is the destination image coordinate of the stamp's
//   top-left local cell (0, 0); cell (sx, sy) lands at (ax+sx, ay+sy);
// - cells outside the destination image are clipped (no wrap, no crash);
// - only mask != 0 cells are written; uncovered cells are untouched;
// - height paste copies RGBA bytes exact and, when both stamp and target
//   carry h16, the u16 truth exact. A target that has h16 but a stamp that
//   does not gets h16 = R*257 (paired invariant); a stamp with h16 pasted
//   onto an 8-bit target keeps its exact 8-bit display bytes;
// - colour paste copies RGBA bytes exact into the target colour grid;
// - the kernels are pure/deterministic: same inputs -> identical bytes.

STAMP_VERSION :: 1
STAMP_MAX_NAME :: 48
MAX_STAMP_PIXELS :: 4096 * 4096

// Stamp is the in-memory stamp (owned buffers; free with stamp_free).
Stamp :: struct {
	name:          string,
	width:         int,
	height:        int,
	mask:          []u8, // width*height, 1 = covered
	mask_count:    int, // number of covered cells
	has_height:    bool,
	height_rgba:   []u8, // width*height*4 exact bytes (0 where uncovered)
	has_h16:       bool,
	height_h16:    []u16, // width*height exact height truth (0 where uncovered)
	has_colour:    bool,
	colour_source: int, // 0 = File grid, 1 = Biome layer
	colour_rgba:   []u8, // width*height*4 exact bytes (0 where uncovered)
	origin_x:      int, // source bbox top-left (metadata)
	origin_y:      int,
}

// Stamp_File is the on-disk JSON shape (version-tagged). Binary planes are
// standard base64 strings; h16 is little-endian byte pairs.
Stamp_File :: struct {
	version:       int,
	name:          string,
	width:         int,
	height:        int,
	mask_count:    int,
	has_height:    bool,
	has_h16:       bool,
	has_colour:    bool,
	colour_source: int,
	origin_x:      int,
	origin_y:      int,
	mask:          string,
	height_rgba:   string,
	height_h16:    string,
	colour_rgba:   string,
}

// Stamp_Paste_Status reports why a paste did or did not write pixels.
Stamp_Paste_Status :: enum {
	Ok,
	No_Plane, // stamp has no plane for this target
	No_Grid, // destination grid is missing/empty
	Bad_Stamp, // stamp buffers are inconsistent
	Off_Grid, // stamp lands entirely outside the destination
}

// Stamp_Apply_Result describes one paste attempt.
Stamp_Apply_Result :: struct {
	covered: int, // total covered cells in the stamp
	written: int, // covered cells inside destination bounds
	clipped: int, // covered cells clipped outside destination bounds
	changed: int, // written cells whose bytes actually changed
	x0:      int, // dirty bbox of written cells (inclusive, dst coords)
	y0:      int,
	x1:      int,
	y1:      int,
}

// stamp_name_ok validates a stamp filename stem (same safe alphabet as
// preset names: a-z A-Z 0-9 - _ space, no traversal, bounded length).
stamp_name_ok :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > STAMP_MAX_NAME {
		return false
	}
	if strings.contains(name, "..") {
		return false
	}
	for r in name {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_' || r == ' '
		if !ok {
			return false
		}
	}
	return true
}

stamp_path :: proc(name: string, allocator := context.allocator) -> (string, bool) {
	if !stamp_name_ok(name) {
		return "", false
	}
	dir := stamps_dir(context.temp_allocator)
	p, _ := filepath.join({dir, strings.concatenate({name, ".json"}, context.temp_allocator)}, allocator)
	return p, true
}

// stamp_free releases an owned stamp and clears it.
stamp_free :: proc(st: ^Stamp) {
	if len(st.name) > 0 {
		delete(st.name)
	}
	if st.mask != nil {
		delete(st.mask)
	}
	if st.height_rgba != nil {
		delete(st.height_rgba)
	}
	if st.height_h16 != nil {
		delete(st.height_h16)
	}
	if st.colour_rgba != nil {
		delete(st.colour_rgba)
	}
	st^ = {}
}

// stamp_clone deep-copies a stamp (heap owned).
stamp_clone :: proc(src: ^Stamp) -> Stamp {
	out := Stamp {
		width         = src.width,
		height        = src.height,
		mask_count    = src.mask_count,
		has_height    = src.has_height,
		has_h16       = src.has_h16,
		has_colour    = src.has_colour,
		colour_source = src.colour_source,
		origin_x      = src.origin_x,
		origin_y      = src.origin_y,
	}
	if len(src.name) > 0 {
		out.name = strings.clone(src.name)
	}
	if src.mask != nil {
		out.mask = make([]u8, len(src.mask))
		copy(out.mask, src.mask)
	}
	if src.height_rgba != nil {
		out.height_rgba = make([]u8, len(src.height_rgba))
		copy(out.height_rgba, src.height_rgba)
	}
	if src.height_h16 != nil {
		out.height_h16 = make([]u16, len(src.height_h16))
		copy(out.height_h16, src.height_h16)
	}
	if src.colour_rgba != nil {
		out.colour_rgba = make([]u8, len(src.colour_rgba))
		copy(out.colour_rgba, src.colour_rgba)
	}
	return out
}

// stamp_encode_h16 packs u16 height values as little-endian byte pairs.
@(private)
_stamp_encode_h16 :: proc(vals: []u16, allocator := context.temp_allocator) -> []u8 {
	out := make([]u8, len(vals) * 2, allocator)
	for v, i in vals {
		out[i*2] = u8(v & 0xff)
		out[i*2+1] = u8(v >> 8)
	}
	return out
}

// _is_regular_file probes dir for one path; used by stamp_list? os.read_dir
// already supplies File_Info, so no extra helper needed.

// stamp_capture crops one selection bbox (inclusive x1/y1) out of the
// source grids into a new stamp. mask is the full source-image mask
// (mask_w*mask_h bytes, nonzero = selected). Height is captured when
// height_grid matches the mask dimensions; colour when colour_grid does.
// Uncovered cells are stored as zero so files are deterministic and carry
// no unrelated source pixels. Returns ok=false for empty/invalid regions.
stamp_capture :: proc(
	name: string,
	x0, y0, x1, y1: int,
	mask: []u8,
	mask_w, mask_h: int,
	height_grid: ^ImageRGBA = nil,
	colour_grid: ^ImageRGBA = nil,
	colour_source := 0,
	allocator := context.allocator,
) -> (
	out: Stamp,
	ok: bool,
) {
	if mask == nil || mask_w <= 0 || mask_h <= 0 || len(mask) < mask_w * mask_h {
		return {}, false
	}
	lo_x := clamp(min(x0, x1), 0, mask_w - 1)
	hi_x := clamp(max(x0, x1), 0, mask_w - 1)
	lo_y := clamp(min(y0, y1), 0, mask_h - 1)
	hi_y := clamp(max(y0, y1), 0, mask_h - 1)
	w := hi_x - lo_x + 1
	h := hi_y - lo_y + 1
	if w <= 0 || h <= 0 || w * h > MAX_STAMP_PIXELS {
		return {}, false
	}
	src_px := mask_w * mask_h
	has_height := height_grid != nil &&
		height_grid.rgba != nil &&
		height_grid.width == mask_w &&
		height_grid.height == mask_h &&
		len(height_grid.rgba) >= src_px * 4
	has_h16 := has_height &&
		height_grid.h16 != nil &&
		len(height_grid.h16) >= src_px
	has_colour := colour_grid != nil &&
		colour_grid.rgba != nil &&
		colour_grid.width == mask_w &&
		colour_grid.height == mask_h &&
		len(colour_grid.rgba) >= src_px * 4

	st := Stamp {
		width         = w,
		height        = h,
		has_height    = has_height,
		has_h16       = has_h16,
		has_colour    = has_colour,
		colour_source = colour_source,
		origin_x      = lo_x,
		origin_y      = lo_y,
	}
	if len(name) > 0 {
		st.name = strings.clone(name, allocator)
	}
	st.mask = make([]u8, w * h, allocator)
	if has_height {
		st.height_rgba = make([]u8, w * h * 4, allocator)
		if has_h16 {
			st.height_h16 = make([]u16, w * h, allocator)
		}
	}
	if has_colour {
		st.colour_rgba = make([]u8, w * h * 4, allocator)
	}
	for sy in 0 ..< h {
		gy := lo_y + sy
		for sx in 0 ..< w {
			gx := lo_x + sx
			si := gy * mask_w + gx
			if mask[si] == 0 {
				continue
			}
			di := sy * w + sx
			st.mask[di] = 1
			st.mask_count += 1
			if has_height {
				so := si * 4
				doff := di * 4
				st.height_rgba[doff] = height_grid.rgba[so]
				st.height_rgba[doff+1] = height_grid.rgba[so+1]
				st.height_rgba[doff+2] = height_grid.rgba[so+2]
				st.height_rgba[doff+3] = height_grid.rgba[so+3]
				if has_h16 {
					st.height_h16[di] = height_grid.h16[si]
				}
			}
			if has_colour {
				so := si * 4
				doff := di * 4
				st.colour_rgba[doff] = colour_grid.rgba[so]
				st.colour_rgba[doff+1] = colour_grid.rgba[so+1]
				st.colour_rgba[doff+2] = colour_grid.rgba[so+2]
				st.colour_rgba[doff+3] = colour_grid.rgba[so+3]
			}
		}
	}
	if st.mask_count == 0 {
		stamp_free(&st)
		return {}, false
	}
	return st, true
}

// stamp_ensure_dir creates the per-user stamps folder.
stamp_ensure_dir :: proc() -> bool {
	dir := stamps_dir(context.temp_allocator)
	return mkdir_all(dir)
}

// stamp_save writes one stamp JSON file (deterministic bytes for the same
// stamp content). False on bad name, invalid buffers, mkdir, encode or I/O
// failure.
stamp_save :: proc(st: ^Stamp) -> bool {
	if st == nil || !stamp_name_ok(st.name) {
		return false
	}
	w := st.width
	h := st.height
	n := w * h
	if w <= 0 || h <= 0 || n > MAX_STAMP_PIXELS {
		return false
	}
	if st.mask == nil || len(st.mask) != n {
		return false
	}
	mask_count := 0
	for v in st.mask {
		if v != 0 {
			mask_count += 1
		}
	}
	if mask_count == 0 || mask_count != st.mask_count {
		return false
	}
	if st.has_height {
		if st.height_rgba == nil || len(st.height_rgba) != n * 4 {
			return false
		}
		if st.has_h16 && (st.height_h16 == nil || len(st.height_h16) != n) {
			return false
		}
	} else if st.has_h16 {
		return false
	}
	if st.has_colour && (st.colour_rgba == nil || len(st.colour_rgba) != n * 4) {
		return false
	}
	path, pok := stamp_path(st.name, context.temp_allocator)
	if !pok || !stamp_ensure_dir() {
		return false
	}
	mask_b64, merr := base64.encode(st.mask, allocator = context.temp_allocator)
	if merr != nil {
		return false
	}
	height_b64 := ""
	if st.has_height {
		v, e := base64.encode(st.height_rgba, allocator = context.temp_allocator)
		if e != nil {
			return false
		}
		height_b64 = v
	}
	h16_b64 := ""
	if st.has_h16 {
		hb := _stamp_encode_h16(st.height_h16, context.temp_allocator)
		v, e := base64.encode(hb, allocator = context.temp_allocator)
		if e != nil {
			return false
		}
		h16_b64 = v
	}
	colour_b64 := ""
	if st.has_colour {
		v, e := base64.encode(st.colour_rgba, allocator = context.temp_allocator)
		if e != nil {
			return false
		}
		colour_b64 = v
	}
	sf := Stamp_File {
		version       = STAMP_VERSION,
		name          = st.name,
		width         = w,
		height        = h,
		mask_count    = st.mask_count,
		has_height    = st.has_height,
		has_h16       = st.has_h16,
		has_colour    = st.has_colour,
		colour_source = st.colour_source,
		origin_x      = st.origin_x,
		origin_y      = st.origin_y,
		mask          = mask_b64,
		height_rgba   = height_b64,
		height_h16    = h16_b64,
		colour_rgba   = colour_b64,
	}
	data, jerr := json.marshal(sf, {pretty = true, use_spaces = true}, context.temp_allocator)
	if jerr != nil {
		return false
	}
	return os.write_entire_file(path, data) == nil
}

// stamp_load reads and validates one stamp file. All buffers + name are
// allocated with allocator (call stamp_free with the same allocator
// semantics — heap default via GUI/CLI). Returns false on missing/corrupt
// files or failed invariants.
stamp_load :: proc(name: string, allocator := context.allocator) -> (out: Stamp, ok: bool) {
	if !stamp_name_ok(name) {
		return {}, false
	}
	path, pok := stamp_path(name, context.temp_allocator)
	if !pok {
		return {}, false
	}
	data, rerr := os.read_entire_file(path, context.temp_allocator)
	if rerr != nil {
		return {}, false
	}
	sf: Stamp_File
	if uerr := json.unmarshal(data, &sf, allocator = context.temp_allocator); uerr != nil {
		return {}, false
	}
	if sf.version != STAMP_VERSION {
		return {}, false
	}
	w := sf.width
	h := sf.height
	n := w * h
	if w <= 0 || h <= 0 || n > MAX_STAMP_PIXELS {
		return {}, false
	}
	if sf.has_h16 && !sf.has_height {
		return {}, false
	}
	mask_tmp := make([]u8, n, context.temp_allocator)
	decoded, derr := base64.decode(sf.mask, allocator = context.temp_allocator)
	if derr != nil || len(decoded) != n {
		return {}, false
	}
	copy(mask_tmp, decoded)
	count := 0
	for v in mask_tmp {
		if v != 0 {
			count += 1
		}
	}
	if count != sf.mask_count || count == 0 {
		return {}, false
	}
	st := Stamp {
		width         = w,
		height        = h,
		mask_count    = count,
		has_height    = sf.has_height,
		has_h16       = sf.has_h16,
		has_colour    = sf.has_colour,
		colour_source = sf.colour_source,
		origin_x      = sf.origin_x,
		origin_y      = sf.origin_y,
	}
	st.name = strings.clone(name, allocator)
	st.mask = make([]u8, n, allocator)
	for i in 0 ..< n {
		st.mask[i] = 1 if mask_tmp[i] != 0 else 0
	}
	if sf.has_height {
		dec, e := base64.decode(sf.height_rgba, allocator = context.temp_allocator)
		if e != nil || len(dec) != n * 4 {
			stamp_free(&st)
			return {}, false
		}
		st.height_rgba = make([]u8, n * 4, allocator)
		copy(st.height_rgba, dec)
		if sf.has_h16 {
			hb, he := base64.decode(sf.height_h16, allocator = context.temp_allocator)
			if he != nil || len(hb) != n * 2 {
				stamp_free(&st)
				return {}, false
			}
			st.height_h16 = make([]u16, n, allocator)
			for i in 0 ..< n {
				st.height_h16[i] = u16(hb[i*2]) | (u16(hb[i*2+1]) << 8)
			}
		}
	}
	if sf.has_colour {
		dec, e := base64.decode(sf.colour_rgba, allocator = context.temp_allocator)
		if e != nil || len(dec) != n * 4 {
			stamp_free(&st)
			return {}, false
		}
		st.colour_rgba = make([]u8, n * 4, allocator)
		copy(st.colour_rgba, dec)
	}
	return st, true
}

// stamp_list returns sorted stamp stems (*.json in the stamps folder).
// Caller owns the strings (empty, non-nil, when none/absent).
stamp_list :: proc(allocator := context.allocator) -> [dynamic]string {
	out := make([dynamic]string, allocator)
	dir := stamps_dir(context.temp_allocator)
	d, oerr := os.open(dir)
	if oerr != nil {
		return out
	}
	defer os.close(d)
	fis, rerr := os.read_dir(d, -1, context.temp_allocator)
	if rerr != nil {
		return out
	}
	defer os.file_info_slice_delete(fis, context.temp_allocator)
	for fi in fis {
		if fi.type != .Regular {
			continue
		}
		name := fi.name
		if !strings.has_suffix(name, ".json") {
			continue
		}
		stem := name[:len(name)-5]
		if !stamp_name_ok(stem) {
			continue
		}
		append(&out, strings.clone(stem, allocator))
	}
	slice.sort(out[:])
	return out
}

stamp_delete :: proc(name: string) -> bool {
	path, ok := stamp_path(name, context.temp_allocator)
	if !ok {
		return false
	}
	return os.remove(path) == nil
}

// stamp_rename moves a stamp to a new name (refuses to clobber another
// existing stamp; updates the embedded name metadata through load/save).
stamp_rename :: proc(old_name, new_name: string) -> bool {
	if !stamp_name_ok(old_name) || !stamp_name_ok(new_name) {
		return false
	}
	if old_name == new_name {
		// Both names resolve to the same file: succeed only when it exists.
		same_path, spok := stamp_path(old_name, context.temp_allocator)
		return spok && os.exists(same_path)
	}
	new_path, npok := stamp_path(new_name, context.temp_allocator)
	if !npok || os.exists(new_path) {
		return false
	}
	old_path, opok := stamp_path(old_name, context.temp_allocator)
	if !opok || !os.exists(old_path) {
		return false
	}
	st, lok := stamp_load(old_name)
	if !lok {
		return false
	}
	defer stamp_free(&st)
	delete(st.name)
	st.name = strings.clone(new_name)
	if !stamp_save(&st) {
		return false
	}
	_ = os.remove(old_path)
	return true
}

// stamp_paste_count counts covered stamp cells that land inside a
// destination of dst_w x dst_h at anchor (ax, ay). Pure bounds helper
// shared by callers that want to validate before pushing undo.
stamp_paste_count :: proc(st: ^Stamp, dst_w, dst_h, ax, ay: int) -> int {
	if st == nil || st.mask == nil || st.width <= 0 || st.height <= 0 || dst_w <= 0 || dst_h <= 0 {
		return 0
	}
	if len(st.mask) != st.width * st.height {
		return 0
	}
	sx0 := max(0, -ax)
	sy0 := max(0, -ay)
	sx1 := min(st.width, dst_w - ax)
	sy1 := min(st.height, dst_h - ay)
	if sx1 <= sx0 || sy1 <= sy0 {
		return 0
	}
	n := 0
	for sy in sy0 ..< sy1 {
		row := sy * st.width
		for sx in sx0 ..< sx1 {
			if st.mask[row + sx] != 0 {
				n += 1
			}
		}
	}
	return n
}

@(private)
_stamp_h16_supported :: proc(img: ^ImageRGBA) -> bool {
	return img.h16 != nil && img.width > 0 && img.height > 0 && len(img.h16) == img.width * img.height
}

// stamp_paste_height writes the stamp's height plane onto dst at anchor
// (ax, ay) = top-left local cell, clipped to dst bounds. See the file
// header for exact semantics. Returns the result and status.
stamp_paste_height :: proc(dst: ^ImageRGBA, st: ^Stamp, ax, ay: int) -> (res: Stamp_Apply_Result, status: Stamp_Paste_Status) {
	if dst == nil || dst.rgba == nil || dst.width <= 0 || dst.height <= 0 || len(dst.rgba) < dst.width * dst.height * 4 {
		return res, .No_Grid
	}
	if st == nil || st.width <= 0 || st.height <= 0 || st.mask == nil || len(st.mask) != st.width * st.height {
		return res, .Bad_Stamp
	}
	if !st.has_height || st.height_rgba == nil || len(st.height_rgba) != st.width * st.height * 4 {
		return res, .No_Plane
	}
	if st.has_h16 && (st.height_h16 == nil || len(st.height_h16) != st.width * st.height) {
		return res, .Bad_Stamp
	}
	sw := st.width
	sh := st.height
	dw := dst.width
	dh := dst.height
	target_h16 := _stamp_h16_supported(dst)
	res.x0 = dw
	res.y0 = dh
	res.x1 = -1
	res.y1 = -1
	sx0 := max(0, -ax)
	sy0 := max(0, -ay)
	sx1 := min(sw, dw - ax)
	sy1 := min(sh, dh - ay)
	in_bounds := sx1 > sx0 && sy1 > sy0
	for sy in 0 ..< sh {
		for sx in 0 ..< sw {
			si := sy * sw + sx
			if st.mask[si] == 0 {
				continue
			}
			res.covered += 1
			if !in_bounds || sx < sx0 || sx >= sx1 || sy < sy0 || sy >= sy1 {
				res.clipped += 1
				continue
			}
			dx := ax + sx
			dy := ay + sy
			di := dy * dw + dx
			so := si * 4
			doff := di * 4
			diff := false
			if dst.rgba[doff] != st.height_rgba[so] ||
				dst.rgba[doff+1] != st.height_rgba[so+1] ||
				dst.rgba[doff+2] != st.height_rgba[so+2] ||
				dst.rgba[doff+3] != st.height_rgba[so+3] {
				diff = true
			}
			dst.rgba[doff] = st.height_rgba[so]
			dst.rgba[doff+1] = st.height_rgba[so+1]
			dst.rgba[doff+2] = st.height_rgba[so+2]
			dst.rgba[doff+3] = st.height_rgba[so+3]
			if target_h16 {
				nv: u16
				if st.has_h16 {
					nv = st.height_h16[si]
				} else {
					nv = u16(st.height_rgba[so]) * 257
				}
				if dst.h16[di] != nv {
					diff = true
				}
				dst.h16[di] = nv
			}
			res.written += 1
			if diff {
				res.changed += 1
			}
			if dx < res.x0 {
				res.x0 = dx
			}
			if dx > res.x1 {
				res.x1 = dx
			}
			if dy < res.y0 {
				res.y0 = dy
			}
			if dy > res.y1 {
				res.y1 = dy
			}
		}
	}
	if res.written == 0 {
		return res, .Off_Grid
	}
	return res, .Ok
}

// stamp_paste_colour writes the stamp's colour plane onto dst at anchor
// (ax, ay), clipped to dst bounds. Only covered cells are copied; exact
// RGBA bytes (alpha included); no h16 changes on colour grids.
stamp_paste_colour :: proc(dst: ^ImageRGBA, st: ^Stamp, ax, ay: int) -> (res: Stamp_Apply_Result, status: Stamp_Paste_Status) {
	if dst == nil || dst.rgba == nil || dst.width <= 0 || dst.height <= 0 || len(dst.rgba) < dst.width * dst.height * 4 {
		return res, .No_Grid
	}
	if st == nil || st.width <= 0 || st.height <= 0 || st.mask == nil || len(st.mask) != st.width * st.height {
		return res, .Bad_Stamp
	}
	if !st.has_colour || st.colour_rgba == nil || len(st.colour_rgba) != st.width * st.height * 4 {
		return res, .No_Plane
	}
	sw := st.width
	sh := st.height
	dw := dst.width
	dh := dst.height
	res.x0 = dw
	res.y0 = dh
	res.x1 = -1
	res.y1 = -1
	sx0 := max(0, -ax)
	sy0 := max(0, -ay)
	sx1 := min(sw, dw - ax)
	sy1 := min(sh, dh - ay)
	in_bounds := sx1 > sx0 && sy1 > sy0
	for sy in 0 ..< sh {
		for sx in 0 ..< sw {
			si := sy * sw + sx
			if st.mask[si] == 0 {
				continue
			}
			res.covered += 1
			if !in_bounds || sx < sx0 || sx >= sx1 || sy < sy0 || sy >= sy1 {
				res.clipped += 1
				continue
			}
			dx := ax + sx
			dy := ay + sy
			di := dy * dw + dx
			so := si * 4
			doff := di * 4
			diff := false
			if dst.rgba[doff] != st.colour_rgba[so] ||
				dst.rgba[doff+1] != st.colour_rgba[so+1] ||
				dst.rgba[doff+2] != st.colour_rgba[so+2] ||
				dst.rgba[doff+3] != st.colour_rgba[so+3] {
				diff = true
			}
			dst.rgba[doff] = st.colour_rgba[so]
			dst.rgba[doff+1] = st.colour_rgba[so+1]
			dst.rgba[doff+2] = st.colour_rgba[so+2]
			dst.rgba[doff+3] = st.colour_rgba[so+3]
			res.written += 1
			if diff {
				res.changed += 1
			}
			if dx < res.x0 {
				res.x0 = dx
			}
			if dx > res.x1 {
				res.x1 = dx
			}
			if dy < res.y0 {
				res.y0 = dy
			}
			if dy > res.y1 {
				res.y1 = dy
			}
		}
	}
	if res.written == 0 {
		return res, .Off_Grid
	}
	return res, .Ok
}

// stamp_status_text is a debug/proof helper naming a status.
stamp_paste_status_name :: proc(s: Stamp_Paste_Status) -> string {
	switch s {
	case .Ok:
		return "ok"
	case .No_Plane:
		return "no_plane"
	case .No_Grid:
		return "no_grid"
	case .Bad_Stamp:
		return "bad_stamp"
	case .Off_Grid:
		return "off_grid"
	}
	return "unknown"
}

// stamp_debug_summary is a compact one-line description for tests/logs.
stamp_summary :: proc(st: ^Stamp, allocator := context.allocator) -> string {
	if st == nil {
		return strings.clone("stamp(nil)", allocator)
	}
	return fmt.aprintf(
		"stamp(%s %dx%d mask=%d H=%t H16=%t C=%t src=%d origin=%d,%d)",
		st.name,
		st.width,
		st.height,
		st.mask_count,
		st.has_height,
		st.has_h16,
		st.has_colour,
		st.colour_source,
		st.origin_x,
		st.origin_y,
		allocator = allocator,
	)
}
