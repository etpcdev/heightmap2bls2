#+build windows
package gui

import "core:path/filepath"
import "core:strings"
import win32 "core:sys/windows"

// Win32 native dialogs (see dialog.odin for the shared dispatcher).
// Classic comdlg32/shell32 trio, not IFileDialog: one blocking call, no
// COM init, no message pump — same semantics as the Linux process_exec
// path. Must run on the main/UI thread (all callers are button handlers
// on the frame thread); never call from the preview/voxel workers.

when ODIN_OS == .Windows {
	// 32k u16s ~= 64 KiB on the temp allocator per call; trivial vs the
	// image buffers. Sized for \\?\ long paths, NOT MAX_PATH (260).
	_WIN32_FILE_BUF :: 32768

	_wlen :: proc(s: []u16) -> int {
		for i in 0 ..< len(s) {
			if s[i] == 0 {
				return i
			}
		}
		return len(s)
	}

	_browse_file_win32 :: proc(title: string, current: string, save: bool) -> (string, bool) {
		file_buf := make([]u16, _WIN32_FILE_BUF, context.temp_allocator)

		init_dir_w: win32.LPCWSTR = nil
		if current != "" {
			if d := filepath.dir(current); d != "" && d != "." {
				init_dir_w = win32.LPCWSTR(win32.utf8_to_wstring(d, context.temp_allocator))
			}
		}
		title_w: win32.LPCWSTR = nil
		if title != "" {
			title_w = win32.LPCWSTR(win32.utf8_to_wstring(title, context.temp_allocator))
		}

		// Filter must be double-null-terminated pairs:
		// "All Files\0*.*\0\0". Built as literal NUL bytes before
		// conversion (the converter works on byte length, so interior
		// NULs survive).
		filter := win32.utf8_to_utf16("All Files\x00*.*\x00\x00", context.temp_allocator)

		ofn := win32.OPENFILENAMEW{
			lStructSize     = size_of(win32.OPENFILENAMEW),
			lpstrFilter     = win32.LPCWSTR(raw_data(filter)),
			lpstrFile       = win32.LPWSTR(raw_data(file_buf)),
			nMaxFile        = _WIN32_FILE_BUF,
			lpstrInitialDir = init_dir_w,
			lpstrTitle      = title_w,
			Flags           = win32.OFN_EXPLORER | win32.OFN_NOCHANGEDIR | win32.OFN_DONTADDTORECENT,
		}
		if save {
			ofn.Flags |= win32.OFN_OVERWRITEPROMPT
			// Pre-seed the filename (not the path) so Save suggests a name.
			if current != "" {
				base := filepath.base(current)
				if base != "" && base != "." {
					bw := win32.utf8_to_utf16(base, context.temp_allocator)
					n := min(len(bw), _WIN32_FILE_BUF - 1)
					copy(file_buf[:n], bw[:n])
					file_buf[n] = 0
				}
			}
		} else {
			ofn.Flags |= win32.OFN_FILEMUSTEXIST | win32.OFN_PATHMUSTEXIST
		}

		ok := win32.GetSaveFileNameW(&ofn) if save else win32.GetOpenFileNameW(&ofn)
		if !ok {
			return "", false // cancel AND error both land here; matches zenity exit_code != 0 handling
		}
		n := _wlen(file_buf)
		if n == 0 {
			return "", false
		}
		sel, err := win32.utf16_to_utf8(file_buf[:n], context.temp_allocator)
		if err != nil || len(strings.trim_space(sel)) == 0 {
			return "", false
		}
		// Clone into the CALLER's allocator: temp strings recycle each frame.
		return strings.clone(sel), true
	}

	_browse_dir_win32 :: proc(title: string, current: string) -> (string, bool) {
		_ = current
		path_buf := make([]u16, _WIN32_FILE_BUF, context.temp_allocator)
		title_w: win32.LPCWSTR = nil
		if title != "" {
			title_w = win32.LPCWSTR(win32.utf8_to_wstring(title, context.temp_allocator))
		}
		bi := win32.BROWSEINFOW{
			lpszTitle = title_w,
			ulFlags   = win32.BIF_RETURNONLYFSDIRS | win32.BIF_NEWDIALOGSTYLE,
		}
		pidl := win32.SHBrowseForFolderW(&bi)
		if pidl == nil {
			return "", false
		}
		defer win32.CoTaskMemFree(pidl)
		if !win32.SHGetPathFromIDListW(pidl, win32.LPWSTR(raw_data(path_buf))) {
			return "", false
		}
		n := _wlen(path_buf)
		if n == 0 {
			return "", false
		}
		sel, err := win32.utf16_to_utf8(path_buf[:n], context.temp_allocator)
		if err != nil || len(sel) == 0 {
			return "", false
		}
		return strings.clone(sel), true
	}
}
