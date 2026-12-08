package utils

import "core:os"
import zlib "vendor:zlib"

// PNG16_SIG is the 8-byte PNG file signature.
PNG16_SIG := [8]u8{137, 80, 78, 71, 13, 10, 26, 10}

// save_image_png16 writes img as a 16-bit grayscale PNG (IHDR bit depth 16,
// color type 0): filter byte 0 per scanline, big-endian samples, a single
// IDAT holding zlib-compressed data, correct CRCs on every chunk.
//
// Pixel source is img.h16 when non-nil with exactly width*height samples,
// else the R byte expanded as v*257 (so an 8-bit image round-trips through
// the high byte). Returns false (no crash, no partial file left behind) on
// any failure: empty path, nil/empty image, dimension mismatch, compression
// or I/O error.
save_image_png16 :: proc(path: string, img: ImageRGBA) -> bool {
	w := img.width
	h := img.height
	if len(path) == 0 || w <= 0 || h <= 0 {
		return false
	}
	n := w * h
	use_h16 := img.h16 != nil
	if use_h16 {
		if len(img.h16) != n {
			return false
		}
	} else if img.rgba == nil || len(img.rgba) < n*4 {
		return false
	}

	// Raw deflate input: one filter byte 0 + big-endian samples per row.
	stride := 1 + 2*w
	raw := make([]u8, h*stride)
	defer delete(raw)
	for y in 0 ..< h {
		base := y * stride
		raw[base] = 0
		for x in 0 ..< w {
			v: u16
			if use_h16 {
				v = img.h16[y*w+x]
			} else {
				v = u16(img.rgba[(y*w+x)*4]) * 257
			}
			raw[base+1+2*x] = u8(v >> 8)
			raw[base+1+2*x+1] = u8(v & 0xff)
		}
	}

	bound := zlib.compressBound(zlib.uLong(len(raw)))
	comp := make([]u8, bound)
	defer delete(comp)
	comp_len := bound
	rc := zlib.compress2(
		([^]zlib.Bytef)(raw_data(comp)),
		&comp_len,
		([^]zlib.Bytef)(raw_data(raw)),
		zlib.uLong(len(raw)),
		PNG_LEVEL,
	)
	if rc != zlib.OK || comp_len == 0 {
		return false
	}
	cl := int(comp_len)

	out := make([dynamic]u8, 0, 8 + 25 + 12 + cl + 12)
	defer delete(out)
	append(&out, ..PNG16_SIG[:])

	wb := _png16_u32be(u32(w))
	hb := _png16_u32be(u32(h))
	ihdr := [13]u8{}
	copy(ihdr[0:4], wb[:])
	copy(ihdr[4:8], hb[:])
	ihdr[8] = 16 // bit depth
	ihdr[9] = 0 // color type 0: grayscale
	ihdr[10] = 0 // compression method
	ihdr[11] = 0 // filter method
	ihdr[12] = 0 // no interlace
	_png16_chunk(&out, {'I', 'H', 'D', 'R'}, ihdr[:])
	_png16_chunk(&out, {'I', 'D', 'A', 'T'}, comp[:cl])
	_png16_chunk(&out, {'I', 'E', 'N', 'D'}, nil)

	if os.write_entire_file(path, out[:]) != nil {
		os.remove(path)
		return false
	}
	return true
}

@(private)
_png16_u32be :: proc(v: u32) -> [4]u8 {
	return {u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v)}
}

// _png16_chunk appends one chunk: be32 length, 4-byte type, data, be32 CRC
// over type+data (zlib crc32 chains, so no scratch copy is needed).
@(private)
_png16_chunk :: proc(out: ^[dynamic]u8, tag: [4]u8, data: []u8) {
	lb := _png16_u32be(u32(len(data)))
	append(out, lb[0], lb[1], lb[2], lb[3])
	append(out, tag[0], tag[1], tag[2], tag[3])
	append(out, ..data)
	crc := zlib.crc32(0, nil, 0)
	t := tag
	crc = zlib.crc32(crc, ([^]zlib.Bytef)(raw_data(t[:])), 4)
	if len(data) > 0 {
		crc = zlib.crc32(crc, ([^]zlib.Bytef)(raw_data(data)), zlib.uInt(len(data)))
	}
	cb := _png16_u32be(u32(crc))
	append(out, cb[0], cb[1], cb[2], cb[3])
}
