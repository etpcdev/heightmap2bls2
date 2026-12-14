package utils

import "core:c"
import "core:fmt"
import "core:math"
import "core:strings"
import stbi "vendor:stb/image"

// PNG_LEVEL plumbing: stb exposes its encoder knobs as globals in the
// stb_image_write archive our write_png call already uses. On Linux we
// declare (not define) them against the always-linked C library — the
// linker resolves them from the vendor archive already in the link set.
// On Windows "system:c" is not a linkable name and ODIN_ROOT carries
// backslashes, so we skip the tuning there and use stb defaults (pixels
// decode bit-identically either way; only encode speed/size differ).
when ODIN_OS != .Windows {
	foreign import cghost "system:c"

	@(private)
	foreign cghost {
		@(link_name="stbi_write_png_compression_level")
		write_png_compression_level: c.int
		@(link_name="stbi_write_force_png_filter")
		write_force_png_filter: c.int
	}
}

// PNG_LEVEL is stb's zlib level (default 8). Measured on 4033² noisy
// biome output it barely matters (level 1 ≈ level 8 in both time and
// bytes: the data is incompressible); the filter search dominates.
PNG_LEVEL :: 1
// PNG_FILTER forces the row filter (stb default -1 = adaptive search
// over all 5 filters per row: most of our encode time on noisy maps).
// 0 (None) skips the search. Measured 4033²: png 3.1 → 1.8s with the
// file 45 → 35MB (adaptive picks wrong filters on noise, so None wins
// both ways). Decodes to bit-identical pixels either way.
PNG_FILTER :: 0

ImageRGBA :: struct {
	width:       int,
	height:      int,
	pixel_bytes: int,
	rgba:        []u8,
	// h16 is the optional 16-bit height truth (0..65535) for heightmaps.
	// When present it wins over the R byte everywhere heights are read;
	// rgba stays as the 8-bit display/export copy derived from it
	// (v = h16 * 255 / 65535, i.e. high byte). Every writer that changes
	// heights updates BOTH (loaders, procgen, brushes, undo restore);
	// nil means legacy 8-bit behaviour. Colour grids never set this.
	h16:         []u16,
}

load_image_rgba :: proc(
	path: string,
	resize_width: i32,
	resize_height: i32,
	allocator := context.allocator,
) -> (
	image: ImageRGBA,
	ok: bool,
) {
	c_path := strings.clone_to_cstring(path, context.temp_allocator)
	width, height, n_channels: c.int
	forced_channels: c.int = 4

	// 16-bit path: true 16-bit greyscale heightmaps carry the height
	// truth in h16. This runs only for files that ARE 16-bit
	// (is_16_bit): stbi.load_16 also succeeds on 8-bit files (upscaled
	// v*257), and routing those through the h16 resampler would change
	// long-standing 8-bit bytes, so 8-bit files stay on the legacy path
	// below with h16 left nil. 16-bit colour files (channels 3/4) stay
	// legacy too: h16 is a height truth, colour grids never set it.
	if stbi.is_16_bit(c_path) {
		img16 := stbi.load_16(c_path, &width, &height, &n_channels, forced_channels)
		if img16 != nil && (n_channels == 1 || n_channels == 2) {
			ok := load_image_rgba_16(img16, int(width), int(height), resize_width, resize_height, allocator, &image)
			stbi.image_free(img16)
			if ok {
				return image, true
			}
		} else if img16 != nil {
			stbi.image_free(img16)
		}
		width, height, n_channels = 0, 0, 0
	}

	img := stbi.load(c_path, &width, &height, &n_channels, forced_channels)

	if img == nil {
		fmt.println("Failed to load image: ", stbi.failure_reason())
		return {}, false
	}

	new_width := c.int(resize_width)
	new_height := c.int(resize_height)
	// 0 (and any nonsensical negative target) means native size; a negative
	// width used to reach the slice `make` below as a negative length.
	if resize_width <= 0 {
		new_width = width
	}
	if resize_height <= 0 {
		new_height = height
	}

	i_width := int(new_width)
	i_height := int(new_height)
	size_bytes := i_width * i_height * int(forced_channels)
	rgba := make([]u8, size_bytes, allocator)
	if new_width == width && new_height == height {
		// Native size: copy exactly. Always running the resampler blurs
		// the image (stbir filters even at 1:1), which corrupts heights
		// and colour indices on unresized loads.
		copy(rgba, img[:size_bytes])
	} else {
		stbi.resize_uint8_linear(
			([^]u8)(img),
			i64(width),
			i64(height),
			i64(width * forced_channels),
			([^]u8)(raw_data(rgba)),
			i64(new_width),
			i64(new_height),
			i64(new_width * forced_channels),
			.RGBA,
		)
	}

	stbi.image_free(img)

	res := ImageRGBA {
		width       = i_width,
		height      = i_height,
		pixel_bytes = 4,
		rgba        = rgba,
	}
	return res, true
}

// load_image_rgba_16 builds the ImageRGBA for a true 16-bit greyscale
// file from its decoded RGBA16 pixels (R channel = height). h16 holds
// the native u16 values; rgba is the derived 8-bit display copy
// (R=G=B=u8(h*255/65535), A=255). Resampling (when the target dims
// differ from native) runs on h16 with the bilinear helper below so the
// rgba copy stays the exact display of the resampled truth.
load_image_rgba_16 :: proc(
	pixels: [^]u16,
	native_w: int,
	native_h: int,
	resize_width: i32,
	resize_height: i32,
	allocator := context.allocator,
	out: ^ImageRGBA,
) -> bool {
	dst_w := native_w
	dst_h := native_h
	if resize_width != 0 {
		dst_w = int(resize_width)
	}
	if resize_height != 0 {
		dst_h = int(resize_height)
	}
	n := native_w * native_h
	full := make([]u16, n, allocator)
	for p in 0 ..< n {
		full[p] = pixels[p*4]
	}
	h16 := full
	if dst_w != native_w || dst_h != native_h {
		h16 = resize_h16_bilinear(full, native_w, native_h, dst_w, dst_h, allocator)
		delete(full)
	}
	rgba := make([]u8, dst_w*dst_h*4, allocator)
	for hv, p in h16 {
		v := u8((u32(hv) * 255) / 65535)
		off := p * 4
		rgba[off] = v
		rgba[off+1] = v
		rgba[off+2] = v
		rgba[off+3] = 255
	}
	out^ = ImageRGBA {
		width       = dst_w,
		height      = dst_h,
		pixel_bytes = 4,
		rgba        = rgba,
		h16         = h16,
	}
	return true
}

// resize_h16_bilinear resamples a u16 height grid to dst dims (centre-
// mapped bilinear in f32, rounded back to u16). Same-size input is
// copied exactly.
resize_h16_bilinear :: proc(src: []u16, sw, sh, dw, dh: int, allocator := context.allocator) -> []u16 {
	out := make([]u16, dw*dh, allocator)
	if dw == sw && dh == sh {
		copy(out, src)
		return out
	}
	x_scale := f32(sw) / f32(dw)
	y_scale := f32(sh) / f32(dh)
	for dy in 0 ..< dh {
		sy := (f32(dy) + 0.5) * y_scale - 0.5
		y0 := int(math.floor(sy))
		fy := sy - f32(y0)
		if y0 < 0 {
			y0 = 0
			fy = 0
		}
		if y0 > sh - 1 {
			y0 = sh - 1
			fy = 0
		}
		y1 := y0 + 1
		if y1 > sh - 1 {
			y1 = sh - 1
		}
		for dx in 0 ..< dw {
			sx := (f32(dx) + 0.5) * x_scale - 0.5
			x0 := int(math.floor(sx))
			fx := sx - f32(x0)
			if x0 < 0 {
				x0 = 0
				fx = 0
			}
			if x0 > sw - 1 {
				x0 = sw - 1
				fx = 0
			}
			x1 := x0 + 1
			if x1 > sw - 1 {
				x1 = sw - 1
			}
			a := f32(src[y0*sw+x0])
			b := f32(src[y0*sw+x1])
			cc := f32(src[y1*sw+x0])
			d := f32(src[y1*sw+x1])
			v := a*(1-fx)*(1-fy) + b*fx*(1-fy) + cc*(1-fx)*fy + d*fx*fy
			out[dy*dw+dx] = u16(math.round(v))
		}
	}
	return out
}

// resize_image_rgba resamples an in-memory RGBA image to dst dims (stbir).
// Same-size input is copied exactly (the resampler blurs even at 1:1).
// Caller owns the returned buffer.
resize_image_rgba :: proc(src: ImageRGBA, dst_w, dst_h: int, allocator := context.allocator) -> ImageRGBA {
	out := make([]u8, dst_w*dst_h*4, allocator)
	if dst_w == src.width && dst_h == src.height {
		copy(out, src.rgba)
	} else {
		stbi.resize_uint8_linear(
			([^]u8)(raw_data(src.rgba)),
			i64(src.width),
			i64(src.height),
			i64(src.width * 4),
			([^]u8)(raw_data(out)),
			i64(dst_w),
			i64(dst_h),
			i64(dst_w * 4),
			.RGBA,
		)
	}
	h16 := ([]u16)(nil)
	if src.h16 != nil && len(src.h16) == src.width*src.height {
		if dst_w == src.width && dst_h == src.height {
			h16 = make([]u16, dst_w*dst_h, allocator)
			copy(h16, src.h16)
		} else {
			h16 = resize_h16_bilinear(src.h16, src.width, src.height, dst_w, dst_h, allocator)
		}
	}
	return ImageRGBA{width = dst_w, height = dst_h, pixel_bytes = 4, rgba = out, h16 = h16}
}

// save_image_png writes an RGBA image to disk (used for heightmap export).
save_image_png :: proc(path: string, img: ImageRGBA) -> bool {
	if img.rgba == nil || img.width <= 0 || img.height <= 0 {
		return false
	}
	when ODIN_OS != .Windows {
		write_png_compression_level = PNG_LEVEL
		write_force_png_filter = PNG_FILTER
	}
	c_path := strings.clone_to_cstring(path, context.temp_allocator)
	rc := stbi.write_png(c_path, c.int(img.width), c.int(img.height), 4, raw_data(img.rgba), c.ptrdiff_t(img.width * 4))
	return rc != 0
}
