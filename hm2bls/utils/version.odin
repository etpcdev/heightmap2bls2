package utils

import "core:strings"

// Release identity: the repo VERSION file is baked into every binary at
// compile time (release tags make it the build identity). Both the GUI
// title bar and `hm2bls-cli --version` report app_version(); the two VMs
// building the same tag therefore stamp the same version.
APP_VERSION_RAW :: string(#load("../../VERSION"))

app_version :: proc() -> string {
	v := strings.trim_space(APP_VERSION_RAW)
	if len(v) == 0 {
		return "dev"
	}
	return v
}
