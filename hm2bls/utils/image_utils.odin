package utils

import "core:c"
import "core:fmt"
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
	return ImageRGBA{width = dst_w, height = dst_h, pixel_bytes = 4, rgba = out}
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
