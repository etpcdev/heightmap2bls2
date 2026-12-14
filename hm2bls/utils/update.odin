package utils

import "core:encoding/json"
import "core:fmt"
import "core:strings"

// ---------------------------------------------------------------------------
// Opt-in update check: gating, GitHub response parsing, comparison
// ---------------------------------------------------------------------------
//
// Policy: off unless the user chose Enable on first launch (or later in
// Help). No request is made while Unasked or Disabled; the GUI proves that by
// only launching the worker for Enabled. Failures (offline, DNS, TLS, non-200,
// bad JSON) are silent by design: the app keeps working and nothing is
// reported.

UPDATE_CHECK_URL :: "https://api.github.com/repos/etpcdev/heightmap2bls2/releases/latest"

// Persisted as Settings.update_check. The numeric values are part of the
// config file format (0 = never asked, 1 = on, 2 = off); do not renumber.
Update_Mode :: enum int {
	Unasked  = 0,
	Enabled  = 1,
	Disabled = 2,
}

update_mode_valid :: proc(v: int) -> Update_Mode {
	switch Update_Mode(v) {
	case .Enabled:
		return .Enabled
	case .Disabled:
		return .Disabled
	case .Unasked:
		return .Unasked
	case:
		return .Unasked
	}
}

// Update_Fetch is the seam used by unit tests: the real implementation is
// http_get_https. The callee owns `body` (callers free it).
Update_Fetch :: #type proc(url, user_agent: string) -> (status: int, body: string, ok: bool)

Update_Outcome :: struct {
	attempted: bool, // a request was actually made (false when gated out)
	reachable: bool, // a 200 with parseable release JSON came back
	newer:     bool,
	version:   string, // release tag without the leading v (allocated)
	url:       string, // release page (allocated)
}

update_outcome_destroy :: proc(o: ^Update_Outcome) {
	if len(o.version) > 0 {
		delete(o.version)
	}
	if len(o.url) > 0 {
		delete(o.url)
	}
	o^ = {}
}

update_user_agent :: proc(version: string) -> string {
	return fmt.tprintf("hm2bls2/%s", version)
}

update_should_start :: proc(mode: Update_Mode, already_started: bool) -> bool {
	return mode == .Enabled && !already_started
}

// update_parse_latest turns a release JSON body into an outcome. It never
// reports an error: malformed JSON / a missing tag simply means !reachable.
update_parse_latest :: proc(current: string, body: string, allocator := context.allocator) -> Update_Outcome {
	Latest_Release :: struct {
		tag_name:   string `json:"tag_name"`,
		html_url:   string `json:"html_url"`,
		prerelease: bool   `json:"prerelease"`,
		draft:      bool   `json:"draft"`,
	}
	rel: Latest_Release
	if json.unmarshal(transmute([]byte)body, &rel, allocator = context.temp_allocator) != nil {
		return {}
	}
	defer {
		if len(rel.tag_name) > 0 {
			delete(rel.tag_name, context.temp_allocator)
		}
		if len(rel.html_url) > 0 {
			delete(rel.html_url, context.temp_allocator)
		}
	}
	if len(rel.tag_name) == 0 {
		return {}
	}

	out := Update_Outcome {
		attempted = true,
		reachable = true,
	}
	tag := strings.trim_space(rel.tag_name)
	out.version = strings.clone(tag[1:] if len(tag) > 0 && (tag[0] == 'v' || tag[0] == 'V') else tag, allocator)
	if len(rel.html_url) > 0 {
		out.url = strings.clone(rel.html_url, allocator)
	} else {
		out.url = strings.clone(fmt.tprintf("https://github.com/etpcdev/heightmap2bls2/releases/tag/%s", tag), allocator)
	}
	if rel.draft || rel.prerelease {
		return out
	}
	out.newer = semver_is_newer(tag, current)
	return out
}

// update_check_with is the whole decision: gate on the persisted mode, call
// the fetcher exactly once when enabled, then compare. The fetcher's body is
// freed here.
update_check_with :: proc(
	mode: Update_Mode,
	current: string,
	fetch: Update_Fetch,
	allocator := context.allocator,
) -> Update_Outcome {
	if mode != .Enabled {
		return {}
	}
	status, body, ok := fetch(UPDATE_CHECK_URL, update_user_agent(current))
	out := Update_Outcome {
		attempted = true,
	}
	defer if len(body) > 0 {
		delete(body)
	}
	if !ok || status != 200 || len(body) == 0 {
		return out
	}
	parsed := update_parse_latest(current, body, allocator)
	parsed.attempted = true
	return parsed
}

// update_http_fetch adapts the four-argument client to the two-argument
// Update_Fetch seam (tests inject their own).
update_http_fetch :: proc(url, user_agent: string) -> (status: int, body: string, ok: bool) {
	return http_get_https(url, user_agent)
}

// update_check is the production wrapper around the real HTTPS client.
update_check :: proc(mode: Update_Mode, current: string, allocator := context.allocator) -> Update_Outcome {
	return update_check_with(mode, current, update_http_fetch, allocator)
}
