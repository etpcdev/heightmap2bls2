package gui

import "core:os"
import "core:path/filepath"
import "core:strings"

// Native system file dialog via zenity (GTK) or kdialog (KDE), whichever is
// installed. The call blocks while the (modal) dialog is open.
Dialog_Tool :: enum {
	None,
	Zenity,
	Kdialog,
}

_dialog_tool: Dialog_Tool
_dialog_probed: bool

dialog_tool :: proc() -> Dialog_Tool {
	if !_dialog_probed {
		_dialog_probed = true
		if _tool_works("zenity") {
			_dialog_tool = .Zenity
		} else if _tool_works("kdialog") {
			_dialog_tool = .Kdialog
		} else {
			_dialog_tool = .None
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
	tool := dialog_tool()
	if tool == .None {
		return "", false
	}

	start := "."
	if current != "" {
		if d := filepath.dir(current); d != "" {
			start = d
		}
	}

	cmd := make([dynamic]string, context.temp_allocator)
	if tool == .Zenity {
		append(&cmd, "zenity", "--file-selection")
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
// browse_dir opens the native dialog to pick a folder (used for the
// Blockland root). Returns (path, true) on selection, ("", false) on
// cancel or when no dialog tool is installed (notably Windows, where
// neither zenity nor kdialog exists -- callers must report gracefully).
browse_dir :: proc(title: string, current: string) -> (string, bool) {
	tool := dialog_tool()
	if tool == .None {
		return "", false
	}
	cmd := make([dynamic]string, context.temp_allocator)
	if tool == .Zenity {
		append(&cmd, "zenity", "--file-selection", "--directory")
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

