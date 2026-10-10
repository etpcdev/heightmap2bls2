package utils

flat_idx :: proc(y, x, width: int) -> int {
	// Convenience function to get offset index in flat arrays
	// Works like rgba[y][x]
	// width -> width of row in array
	return y * width + x
}
