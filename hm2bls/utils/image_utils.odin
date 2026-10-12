package utils

import "core:c"
import "core:fmt"
import "core:strings"
import stbi "vendor:stb/image"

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
	c_path := strings.clone_to_cstring(path, context.temp_allocator)
	rc := stbi.write_png(c_path, c.int(img.width), c.int(img.height), 4, raw_data(img.rgba), c.int(img.width * 4))
	return rc != 0
}
