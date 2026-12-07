package utils

import "core:c"
import "core:fmt"
import "core:strings"
import stbi "vendor:stb/image"

// PNG_LEVEL plumbing: stb exposes its encoder knobs as globals in the
// same statically-linked archive our write_png call already uses, so we
// declare (not define) the one we need against the always-linked C
// library — the linker resolves it from the vendor archive already in
// the link set. No new dependency, no vendor change, same behavior on
// Linux/Windows (same stb source builds both archives).
foreign import cghost "system:c"

@(private)
foreign cghost {
	@(link_name="stbi_write_png_compression_level")
	write_png_compression_level: c.int
	@(link_name="stbi_write_force_png_filter")
	write_force_png_filter: c.int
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
	img := stbi.load(c_path, &width, &height, &n_channels, forced_channels)

	if img == nil {
		fmt.println("Failed to load image: ", stbi.failure_reason())
		return {}, false
	}

	new_width := c.int(resize_width)
	new_height := c.int(resize_height)
	if resize_width == 0 {
		new_width = width
	}
	if resize_height == 0 {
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
		stbi.resize_uint8(
			([^]u8)(img),
			width,
			height,
			width * forced_channels,
			([^]u8)(raw_data(rgba)),
			new_width,
			new_height,
			new_width * forced_channels,
			forced_channels,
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

// resize_image_rgba resamples an in-memory RGBA image to dst dims (stbir).
// Same-size input is copied exactly (the resampler blurs even at 1:1).
// Caller owns the returned buffer.
resize_image_rgba :: proc(src: ImageRGBA, dst_w, dst_h: int, allocator := context.allocator) -> ImageRGBA {
	out := make([]u8, dst_w*dst_h*4, allocator)
	if dst_w == src.width && dst_h == src.height {
		copy(out, src.rgba)
	} else {
		stbi.resize_uint8(
			([^]u8)(raw_data(src.rgba)),
			c.int(src.width),
			c.int(src.height),
			c.int(src.width * 4),
			([^]u8)(raw_data(out)),
			c.int(dst_w),
			c.int(dst_h),
			c.int(dst_w * 4),
			4,
		)
	}
	return ImageRGBA{width = dst_w, height = dst_h, pixel_bytes = 4, rgba = out}
}

// save_image_png writes an RGBA image to disk (used for heightmap export).
save_image_png :: proc(path: string, img: ImageRGBA) -> bool {
	if img.rgba == nil || img.width <= 0 || img.height <= 0 {
		return false
	}
	write_png_compression_level = PNG_LEVEL
	write_force_png_filter = PNG_FILTER
	c_path := strings.clone_to_cstring(path, context.temp_allocator)
	rc := stbi.write_png(c_path, c.int(img.width), c.int(img.height), 4, raw_data(img.rgba), c.int(img.width * 4))
	return rc != 0
}
