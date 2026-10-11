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
