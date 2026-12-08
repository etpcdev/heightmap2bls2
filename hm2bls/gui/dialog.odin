package gui

import "core:os"
import "core:path/filepath"
import "core:strings"

// Native system dialogs, auto-detected per session: Linux uses zenity
// (GTK) / qarma (Qt zenity clone, CLI-compatible) / kdialog (KDE) chosen
// via XDG_CURRENT_DESKTOP with graceful fallback; Windows uses Win32
// GetOpenFileNameW / GetSaveFileNameW / SHBrowseForFolderW (see
// dialog_windows.odin, no new dependencies). NOT an in-app browser.
// The call blocks while the (modal) dialog is open, on the frame thread.
Dialog_Tool :: enum {
	None,
	Zenity,
	Qarma,
	Kdialog,
	Win32,
}

_dialog_tool: Dialog_Tool
_dialog_probed: bool

dialog_tool :: proc() -> Dialog_Tool {
	if !_dialog_probed {
		_dialog_probed = true
		when ODIN_OS == .Windows {
			_dialog_tool = .Win32 // always present, no probing
		} else {
			// Session-aware order: KDE desktops prefer kdialog,
			// everything else prefers zenity/qarma.
			desktop := os.get_env("XDG_CURRENT_DESKTOP", context.temp_allocator)
			is_kde := strings.contains(strings.to_lower(desktop, context.temp_allocator), "kde")
			if is_kde {
				if _tool_works("kdialog") {
					_dialog_tool = .Kdialog
				} else if _tool_works("zenity") {
					_dialog_tool = .Zenity
				} else if _tool_works("qarma") {
					_dialog_tool = .Qarma
				} else {
					_dialog_tool = .None
				}
			} else {
				if _tool_works("zenity") {
					_dialog_tool = .Zenity
				} else if _tool_works("qarma") {
					_dialog_tool = .Qarma
				} else if _tool_works("kdialog") {
					_dialog_tool = .Kdialog
				} else {
					_dialog_tool = .None
				}
			}
			// NOTE: xdg-desktop-portal is deliberately NOT shelled out to.
			// zenity/qarma already talk to the portal backend themselves
			// on Flatpak/GNOME; calling portal D-Bus directly would be a
			// new dependency for no gain.
		}
	}
	return _dialog_tool
}

_tool_works :: proc(tool: string) -> bool {
	cmd := []string{tool, "--version"}
	_, _, _, err := os.process_exec(os.Process_Desc{command = cmd}, context.temp_allocator)
	return err == nil
}

// browse_file opens the native dialog. save=false picks an existing file,
// save=true picks an output path. Returns (path, true) on selection,
// ("", false) on cancel or when no dialog tool is installed.
browse_file :: proc(title: string, current: string, save: bool) -> (string, bool) {
	when ODIN_OS == .Windows {
		return _browse_file_win32(title, current, save)
	} else {
		if dialog_tool() == .None {
			return "", false
		}
		return _browse_file_linux(dialog_tool(), title, current, save)
	}
}

// browse_dir opens the native dialog to pick a folder (used for the
// Blockland root). Returns (path, true) on selection, ("", false) on
// cancel or when no dialog tool is installed (Linux only now: Windows
// always has SHBrowseForFolderW -- callers still report gracefully).
browse_dir :: proc(title: string, current: string) -> (string, bool) {
	when ODIN_OS == .Windows {
		return _browse_dir_win32(title, current)
	} else {
		if dialog_tool() == .None {
			return "", false
		}
		return _browse_dir_linux(dialog_tool(), title, current)
	}
}

when ODIN_OS != .Windows {
	_browse_file_linux :: proc(tool: Dialog_Tool, title: string, current: string, save: bool) -> (string, bool) {
		start := "."
		if current != "" {
			if d := filepath.dir(current); d != "" {
				start = d
			}
		}

		cmd := make([dynamic]string, context.temp_allocator)
		// qarma is CLI-compatible with zenity by design: same argv.
		if tool == .Zenity || tool == .Qarma {
			append(&cmd, "zenity" if tool == .Zenity else "qarma", "--file-selection")
			if save {
				append(&cmd, "--save", "--confirm-overwrite")
			}
			append(&cmd, "--title", title)
			if current != "" {
				append(&cmd, "--filename", current)
			}
		} else {
			if save {
				append(&cmd, "kdialog", "--getsavefilename", start, "--title", title)
			} else {
				append(&cmd, "kdialog", "--getopenfilename", start, "--title", title)
			}
		}

		state, out, _, err := os.process_exec(os.Process_Desc{command = cmd[:]}, context.temp_allocator)
		if err != nil || state.exit_code != 0 {
			return "", false
		}
		sel := strings.trim_space(string(out))
		if len(sel) == 0 {
			return "", false
		}
		return strings.clone(sel), true
	}

	_browse_dir_linux :: proc(tool: Dialog_Tool, title: string, current: string) -> (string, bool) {
		cmd := make([dynamic]string, context.temp_allocator)
		if tool == .Zenity || tool == .Qarma {
			append(&cmd, "zenity" if tool == .Zenity else "qarma", "--file-selection", "--directory")
			append(&cmd, "--title", title)
			if current != "" {
				append(&cmd, "--filename", current)
			}
		} else {
			start := current if current != "" else "."
			append(&cmd, "kdialog", "--getexistingdirectory", start, "--title", title)
		}
		state, out, _, err := os.process_exec(os.Process_Desc{command = cmd[:]}, context.temp_allocator)
		if err != nil || state.exit_code != 0 {
			return "", false
		}
		sel := strings.trim_space(string(out))
		if len(sel) == 0 {
			return "", false
		}
		return strings.clone(sel), true
	}
}
