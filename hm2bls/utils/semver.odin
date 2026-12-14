package utils

import "core:strconv"
import "core:strings"

// ---------------------------------------------------------------------------
// Semantic versions for the opt-in update check
// ---------------------------------------------------------------------------
//
// The release tag is compared against the baked-in VERSION. Only the numeric
// major.minor.patch triple takes part: a leading v/V is stripped, build
// metadata (+...) is ignored, and a prerelease suffix (-rc1) makes the tag
// ineligible (the /releases/latest endpoint already excludes prereleases, but
// the guard is cheap and keeps a hand-hit tag from ever advertising itself).
// Missing components count as 0, so "1.2" equals "1.2.0".

Semver :: struct {
	major: int,
	minor: int,
	patch: int,
	pre:   bool, // has a non-empty -prerelease suffix
	ok:    bool,
}

// semver_parse is deliberately strict: anything that is not
// [v]N[.N[.N]][-pre][+build] parses as !ok. Callers treat that as "not newer"
// rather than guessing.
semver_parse :: proc(s: string) -> Semver {
	out: Semver
	t := strings.trim_space(s)
	if len(t) == 0 {
		return out
	}
	if t[0] == 'v' || t[0] == 'V' {
		t = t[1:]
	}
	if len(t) == 0 {
		return out
	}

	// Build metadata never affects precedence.
	if i := strings.index_byte(t, '+'); i >= 0 {
		t = t[:i]
	}
	// Prerelease: keep the flag, compare only the numeric base.
	if i := strings.index_byte(t, '-'); i >= 0 {
		out.pre = i + 1 < len(t)
		t = t[:i]
	}
	if len(t) == 0 {
		return out
	}

	parts := strings.split(t, ".", context.temp_allocator)
	if len(parts) > 3 {
		return out
	}
	nums: [3]int
	for p, i in parts {
		if len(p) == 0 {
			return out
		}
		n, ok := strconv.parse_int(p, 10)
		if !ok || n < 0 {
			return out
		}
		nums[i] = n
	}
	out.major = nums[0]
	out.minor = nums[1]
	out.patch = nums[2]
	out.ok = true
	return out
}

// semver_compare returns -1/0/1 for a<b/a==b/a>b. Invalid inputs are equal
// (0) so a caller can only ever get a definite "newer" from two valid tags.
semver_compare :: proc(a, b: Semver) -> int {
	if !a.ok || !b.ok {
		return 0
	}
	if a.major != b.major {
		return 1 if a.major > b.major else -1
	}
	if a.minor != b.minor {
		return 1 if a.minor > b.minor else -1
	}
	if a.patch != b.patch {
		return 1 if a.patch > b.patch else -1
	}
	// Same numeric base: a stable release outranks its prereleases.
	if a.pre != b.pre {
		return -1 if a.pre else 1
	}
	return 0
}

// semver_is_newer reports whether candidate should be advertised over
// current. Prerelease candidates are always ignored.
semver_is_newer :: proc(candidate, current: string) -> bool {
	c := semver_parse(candidate)
	if !c.ok || c.pre {
		return false
	}
	cur := semver_parse(current)
	if !cur.ok {
		return false
	}
	return semver_compare(c, cur) > 0
}
