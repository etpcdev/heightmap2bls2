package utils

import "core:encoding/json"
import "core:strings"
import "core:testing"

@(test)
test_semver_compare_and_newer :: proc(t: ^testing.T) {
	testing.expect(t, semver_is_newer("1.0.10", "1.0.9"))
	testing.expect(t, semver_is_newer("v1.2.0", "1.1.9"))
	testing.expect(t, semver_is_newer("1.2.1", "v1.2.0"))
	testing.expect(t, !semver_is_newer("1.0.9", "1.0.10"))
	testing.expect(t, !semver_is_newer("v0.1.0", "0.1.0"))
	testing.expect(t, !semver_is_newer("1.2.0-rc1", "1.1.0"))
	testing.expect(t, !semver_is_newer("1.2.0-rc.1", "1.2.0"))
	testing.expect(t, !semver_is_newer("garbage", "1.0.0"))
	testing.expect(t, !semver_is_newer("1.0.0", "garbage"))
	// Missing components are zero; build metadata is ignored.
	testing.expect(t, semver_is_newer("1.3", "1.2.99"))
	testing.expect(t, !semver_is_newer("1.2.0+build5", "1.2.0"))
	// Stable outranks its prerelease at the same numeric base.
	a := semver_parse("1.2.0")
	b := semver_parse("1.2.0-rc1")
	testing.expect(t, semver_compare(a, b) > 0)
}

@(test)
test_update_parse_latest :: proc(t: ^testing.T) {
	body := `{"tag_name":"v0.2.0","html_url":"https://github.com/etpcdev/heightmap2bls2/releases/tag/v0.2.0","prerelease":false,"draft":false}`
	out := update_parse_latest("0.1.0", body)
	defer update_outcome_destroy(&out)
	testing.expect(t, out.attempted)
	testing.expect(t, out.reachable)
	testing.expect(t, out.newer)
	testing.expect_value(t, out.version, "0.2.0")
	testing.expect_value(t, out.url, "https://github.com/etpcdev/heightmap2bls2/releases/tag/v0.2.0")

	same := update_parse_latest("0.2.0", body)
	defer update_outcome_destroy(&same)
	testing.expect(t, same.reachable)
	testing.expect(t, !same.newer)

	older := `{"tag_name":"v0.0.9","html_url":"https://example.invalid/x"}`
	o := update_parse_latest("0.1.0", older)
	defer update_outcome_destroy(&o)
	testing.expect(t, o.reachable)
	testing.expect(t, !o.newer)

	pre := `{"tag_name":"v0.2.0-rc1","html_url":"https://example.invalid/x"}`
	p := update_parse_latest("0.1.0", pre)
	defer update_outcome_destroy(&p)
	testing.expect(t, p.reachable)
	testing.expect(t, !p.newer) // prerelease tags are ignored

	bad := update_parse_latest("0.1.0", `{"not":"a release"}`)
	defer update_outcome_destroy(&bad)
	testing.expect(t, !bad.reachable)

	garbage := update_parse_latest("0.1.0", `not json`)
	defer update_outcome_destroy(&garbage)
	testing.expect(t, !garbage.reachable)
}

_test_fake_calls: int

_test_fake_ok :: proc(url, ua: string) -> (int, string, bool) {
	_test_fake_calls += 1
	return 200, strings.clone(`{"tag_name":"v0.2.0","html_url":"https://example.invalid/x"}`), true
}

@(test)
test_update_gating_makes_zero_requests :: proc(t: ^testing.T) {
	_test_fake_calls = 0
	for mode in ([]Update_Mode{.Unasked, .Disabled}) {
		out := update_check_with(mode, "0.1.0", _test_fake_ok)
		testing.expect(t, !out.attempted)
		testing.expect(t, !out.reachable)
		testing.expect(t, !out.newer)
	}
	testing.expect_value(t, _test_fake_calls, 0)

	out := update_check_with(.Enabled, "0.1.0", _test_fake_ok)
	defer update_outcome_destroy(&out)
	testing.expect(t, out.attempted)
	testing.expect(t, out.reachable)
	testing.expect(t, out.newer)
	testing.expect_value(t, _test_fake_calls, 1)

	testing.expect(t, update_should_start(.Enabled, false))
	testing.expect(t, !update_should_start(.Enabled, true))
	testing.expect(t, !update_should_start(.Disabled, false))
	testing.expect(t, !update_should_start(.Unasked, false))
}

@(test)
test_update_failure_is_silent :: proc(t: ^testing.T) {
	offline := proc(url, ua: string) -> (int, string, bool) {
		return 0, "", false
	}
	out := update_check_with(.Enabled, "0.1.0", offline)
	testing.expect(t, out.attempted)
	testing.expect(t, !out.reachable)
	testing.expect(t, !out.newer)
	testing.expect_value(t, out.version, "")

	not_found := proc(url, ua: string) -> (int, string, bool) {
		return 404, strings.clone(`{"message":"Not Found"}`), true
	}
	o := update_check_with(.Enabled, "0.1.0", not_found)
	testing.expect(t, o.attempted)
	testing.expect(t, !o.reachable)
	testing.expect(t, !o.newer)

	timeoutish := proc(url, ua: string) -> (int, string, bool) {
		return 0, "", false
	}
	s := update_check_with(.Enabled, "0.1.0", timeoutish)
	testing.expect(t, !s.reachable)
}

@(test)
test_http_response_parsing :: proc(t: ^testing.T) {
	// Content-Length framing.
	raw := "HTTP/1.1 200 OK\r\nContent-Length: 11\r\nContent-Type: application/json\r\n\r\n{\"ok\":true}"
	st, body, ok := http_parse_response(transmute([]byte)raw)
	defer if len(body) > 0 { delete(body) }
	testing.expect(t, ok)
	testing.expect_value(t, st, 200)
	testing.expect_value(t, body, `{"ok":true}`)

	// Chunked framing, with a chunk extension and a trailing header.
	chunked := "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" +
		"5;foo=bar\r\nhello\r\n" +
		"6\r\n world\r\n" +
		"0\r\nX-Trailer: y\r\n\r\n"
	cst, cbody, cok := http_parse_response(transmute([]byte)chunked)
	defer if len(cbody) > 0 { delete(cbody) }
	testing.expect(t, cok)
	testing.expect_value(t, cst, 200)
	testing.expect_value(t, cbody, "hello world")

	// Non-200 is still a valid response (the caller decides to stay silent).
	nraw := "HTTP/1.1 404 Not Found\r\nContent-Length: 2\r\n\r\n{}"
	nst, nbody, nok := http_parse_response(transmute([]byte)nraw)
	defer if len(nbody) > 0 { delete(nbody) }
	testing.expect(t, nok)
	testing.expect_value(t, nst, 404)

	// Malformed / truncated responses parse as failure.
	_, _, bad_ok := http_parse_response(transmute([]byte)string("nonsense"))
	testing.expect(t, !bad_ok)
	_, _, trunc_ok := http_parse_response(transmute([]byte)string("HTTP/1.1 200 OK\r\nContent-Length: 99\r\n\r\nshort"))
	testing.expect(t, !trunc_ok)
}

@(test)
test_update_user_agent :: proc(t: ^testing.T) {
	testing.expect_value(t, update_user_agent("0.1.0"), "hm2bls2/0.1.0")
}

@(test)
test_old_settings_default_to_unasked :: proc(t: ^testing.T) {
	// A pre-upgrade Settings JSON has no update_check field: it must load as
	// 0 = Unasked so the opt-in prompt is shown once after upgrading.
	s: Settings
	old := `{"version":1,"target_w":250,"target_l":250,"step":1,"bl_id":999999}`
	testing.expect(t, json.unmarshal(transmute([]byte)old, &s) == nil)
	testing.expect_value(t, s.update_check, 0)
	testing.expect_value(t, update_mode_valid(s.update_check), Update_Mode.Unasked)
	testing.expect_value(t, update_mode_valid(99), Update_Mode.Unasked)
	testing.expect_value(t, update_mode_valid(1), Update_Mode.Enabled)
	testing.expect_value(t, update_mode_valid(2), Update_Mode.Disabled)
}
