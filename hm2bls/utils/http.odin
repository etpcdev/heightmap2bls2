package utils

import "core:crypto/tls"
import "core:fmt"
import "core:net"
import "core:strconv"
import "core:strings"
import "core:time"

// ---------------------------------------------------------------------------
// Minimal HTTPS GET (core:net + core:crypto/tls, no third-party runtime)
// ---------------------------------------------------------------------------
//
// The update check needs one small, read-only GET. libcurl is not an option:
// the Windows vendor libs are not staged in this Odin install and a dynamic
// libcurl would break the single-exe rule. Odin's stdlib TLS client verifies
// against the operating system's root store (core:crypto/cert_store: unix
// bundle / Win32 CertGetCertificateChain), so the same code is self-contained
// on both targets.
//
// This is intentionally a tiny HTTP/1.1 client: GET, Connection: close,
// Content-Length or chunked bodies, no redirects, no compression, bounded
// reads. Anything outside that contract is a silent failure — the caller only
// ever needs "latest release JSON or nothing".

HTTP_GET_TIMEOUT :: 5 * time.Second
HTTP_GET_MAX_RAW :: 2 * 1024 * 1024

// http_get_https performs one verified HTTPS GET. ok is true only when a
// complete, well-formed HTTP response was received (status may still be
// non-200); body is caller-owned.
http_get_https :: proc(
	url: string,
	user_agent: string,
	timeout := HTTP_GET_TIMEOUT,
	allocator := context.allocator,
) -> (
	status: int,
	body: string,
	ok: bool,
) {
	scheme, host, path, pok := http_split_url(url)
	if !pok || scheme != "https" || host == "" {
		return 0, "", false
	}
	if path == "" {
		path = "/"
	}

	tcp, derr := net.dial_tcp_from_hostname_with_port_override(host, 443)
	if derr != nil {
		return 0, "", false
	}
	// Bounds the blocking handshake/read/write path. DNS + connect are still
	// OS calls with their own (short) behaviour; the worker thread means the
	// UI never waits on any of it.
	_ = net.set_option(tcp, .Receive_Timeout, timeout)
	_ = net.set_option(tcp, .Send_Timeout, timeout)

	sock: tls.Socket
	if err := tls.client_handshake(&sock, tcp, host, nil); err != nil {
		net.close(tcp)
		return 0, "", false
	}
	defer tls.close(&sock)

	req := fmt.tprintf(
		"GET %s HTTP/1.1\r\nHost: %s\r\nUser-Agent: %s\r\nAccept: application/vnd.github+json\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n",
		path, host, user_agent,
	)
	if _, err := tls.send(&sock, transmute([]byte)req); err != nil {
		return 0, "", false
	}

	raw := make([dynamic]byte, context.temp_allocator)
	tmp: [4096]byte
	started := time.tick_now()
	for {
		n, err := tls.recv(&sock, tmp[:])
		if n > 0 {
			if len(raw) + n > HTTP_GET_MAX_RAW {
				return 0, "", false
			}
			append(&raw, ..tmp[:n])
		}
		if err != nil {
			// Close_Notify is the normal end of a Connection: close body.
			break
		}
		if n == 0 {
			break
		}
		if time.tick_since(started) > timeout {
			return 0, "", false
		}
	}
	if len(raw) == 0 {
		return 0, "", false
	}
	return http_parse_response(raw[:], allocator)
}

// http_split_url is the tiny parser this client needs (scheme://host/path).
// No userinfo, query or fragment support: the update URL is a fixed constant.
http_split_url :: proc(url: string) -> (scheme, host, path: string, ok: bool) {
	i := strings.index(url, "://")
	if i <= 0 {
		return
	}
	scheme = url[:i]
	rest := url[i + 3:]
	slash := strings.index_byte(rest, '/')
	if slash < 0 {
		host = rest
		path = "/"
	} else {
		host = rest[:slash]
		path = rest[slash:]
	}
	if len(host) == 0 {
		return
	}
	return scheme, host, path, true
}

// http_parse_response splits status line, headers and body. It follows
// Content-Length when present, decodes Transfer-Encoding: chunked, and
// otherwise treats the rest of the stream as the body (Connection: close).
// The returned body is allocated with allocator.
http_parse_response :: proc(raw: []byte, allocator := context.allocator) -> (status: int, body: string, ok: bool) {
	s := string(raw)
	sep := strings.index(s, "\r\n\r\n")
	sep_len := 4
	if sep < 0 {
		sep = strings.index(s, "\n\n")
		sep_len = 2
	}
	if sep < 0 {
		return 0, "", false
	}
	head := s[:sep]
	rest := s[sep + sep_len:]

	lines := strings.split(head, "\n", context.temp_allocator)
	if len(lines) == 0 {
		return 0, "", false
	}
	status_line := strings.trim_space(lines[0])
	fields := strings.split(status_line, " ", context.temp_allocator)
	if len(fields) < 2 || !strings.has_prefix(fields[0], "HTTP/") {
		return 0, "", false
	}
	st, sok := strconv.parse_int(fields[1], 10)
	if !sok || st < 100 || st > 599 {
		return 0, "", false
	}
	status = st

	content_length := -1
	chunked := false
	for line in lines[1:] {
		l := strings.trim_space(line)
		colon := strings.index_byte(l, ':')
		if colon <= 0 {
			continue
		}
		name := strings.to_lower(strings.trim_space(l[:colon]), context.temp_allocator)
		value := strings.trim_space(l[colon + 1:])
		switch name {
		case "content-length":
			if n, nok := strconv.parse_int(value, 10); nok && n >= 0 {
				content_length = n
			}
		case "transfer-encoding":
			if strings.contains(strings.to_lower(value, context.temp_allocator), "chunked") {
				chunked = true
			}
		}
	}

	if chunked {
		decoded, dok := http_dechunk(rest, allocator)
		if !dok {
			return 0, "", false
		}
		return status, decoded, true
	}
	if content_length >= 0 {
		if content_length > len(rest) {
			return 0, "", false
		}
		return status, strings.clone(rest[:content_length], allocator), true
	}
	return status, strings.clone(rest, allocator), true
}

// http_dechunk decodes a Transfer-Encoding: chunked body. Chunk extensions
// (;name=value) are ignored. Returns false on any malformed framing.
http_dechunk :: proc(data: string, allocator := context.allocator) -> (out: string, ok: bool) {
	if len(data) == 0 {
		return strings.clone("", allocator), true
	}
	buf := make([dynamic]byte, context.temp_allocator)
	pos := 0
	for {
		line_end := strings.index(data[pos:], "\r\n")
		step := 2
		if line_end < 0 {
			line_end = strings.index_byte(data[pos:], '\n')
			step = 1
		}
		if line_end < 0 {
			return "", false
		}
		line := strings.trim_space(data[pos:pos + line_end])
		if semi := strings.index_byte(line, ';'); semi >= 0 {
			line = strings.trim_space(line[:semi])
		}
		if len(line) == 0 {
			return "", false
		}
		n, nok := strconv.parse_int(line, 16)
		if !nok || n < 0 {
			return "", false
		}
		pos += line_end + step
		if n == 0 {
			// Trailing headers end with an empty line; ignore them.
			break
		}
		if pos + n > len(data) {
			return "", false
		}
		append(&buf, ..transmute([]byte)data[pos:pos + n])
		pos += n
		if pos + 1 < len(data) && data[pos] == '\r' && data[pos + 1] == '\n' {
			pos += 2
		} else if pos < len(data) && data[pos] == '\n' {
			pos += 1
		} else {
			return "", false
		}
	}
	return strings.clone(string(buf[:]), allocator), true
}
