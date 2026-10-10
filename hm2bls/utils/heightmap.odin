package utils

HeightMap :: struct {
	width:  int,
	height: int,
	data:   []f32,
}

heightmap_from_image_rgba :: proc(
	image: ImageRGBA,
	allocator := context.allocator,
) -> (
	height_map: HeightMap,
	ok: bool,
) {
	// Convert the red channel (B&W image) into normalised height 0.0 -> 1.0
	size := image.height * image.width
	size_bytes := size * image.pixel_bytes
	hm_data := make([]f32, size, allocator)

	j := 0
	for i := 0; i < size_bytes; i += 4 {
		hm_data[j] = f32(image.rgba[i]) / 255.0
		j += 1
	}

	res := HeightMap {
		width  = image.width,
		height = image.height,
		data   = hm_data,
	}

	return res, true
}
