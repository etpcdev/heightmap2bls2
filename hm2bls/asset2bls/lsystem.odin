package asset2bls

import "core:math"
import "core:strings"

// Stochastic, context-free bracketed L-systems (Prusinkiewicz & Lindenmayer,
// "The Algorithmic Beauty of Plants", 1990) with a 3D turtle.
//
// Turtle alphabet:
//   F  draw a segment forward       f  move forward without drawing
//   +  yaw left   -  yaw right      &  pitch down   ^  pitch up
//   \  roll left  /  roll right     |  turn around
//   [  push state ]  pop state      !  shrink radius and step
//   L  leaf blob at the current position
// Any other symbol is ignored by the turtle (useful as rewrite placeholders).

L_Rule :: struct {
	symbol:      u8,
	replacement: string,
	weight:      f32, // relative probability among rules for the same symbol
}

lsystem_expand :: proc(axiom: string, rules: []L_Rule, iterations: int, r: ^Rng, allocator := context.allocator) -> string {
	cur := strings.clone(axiom, allocator)
	for _ in 0 ..< iterations {
		sb := strings.builder_make(allocator)
		for i in 0 ..< len(cur) {
			c := cur[i]
			total: f32 = 0
			for rule in rules {
				if rule.symbol == c {
					total += rule.weight
				}
			}
			if total <= 0 {
				strings.write_byte(&sb, c)
				continue
			}
			x := rng_float(r) * total
			chosen := ""
			for rule in rules {
				if rule.symbol != c {
					continue
				}
				chosen = rule.replacement
				x -= rule.weight
				if x < 0 {
					break
				}
			}
			strings.write_string(&sb, chosen)
		}
		delete(cur, allocator)
		cur = strings.to_string(sb)
	}
	return cur
}

Turtle_Config :: struct {
	step:         f32, // studs per F
	angle:        f32, // degrees per turn symbol
	angle_jitter: f32, // random +/- degrees added to every turn
	radius:       f32, // initial segment radius
	radius_decay: f32, // multiplier applied by '!'
	step_decay:   f32, // multiplier applied by '!'
	tropism:      Vec3, // bend towards this vector after every F
	tropism_k:    f32,
	leaf_radius:  f32,
	leaf_vscale:  f32,
}

@(private = "file")
Turtle :: struct {
	pos:     Vec3,
	h, l, u: Vec3, // heading, left, up
	radius:  f32,
	step:    f32,
	depth:   i32,
}

// Interprets an L-system string, appending segments and leaves to `s`.
lsystem_interpret :: proc(s: ^Skeleton, str: string, cfg: Turtle_Config, origin: Vec3, heading: Vec3, r: ^Rng) {
	t := Turtle {
		pos    = origin,
		h      = normalize3(heading),
		radius = cfg.radius,
		step   = cfg.step,
	}
	t.l = perpendicular(t.h)
	t.u = cross3(t.h, t.l)
	stack := make([dynamic]Turtle, context.temp_allocator)
	turn :: proc(cfg: Turtle_Config, r: ^Rng, sign: f32) -> f32 {
		return (cfg.angle + rng_signed(r) * cfg.angle_jitter) * sign * math.RAD_PER_DEG
	}
	for i in 0 ..< len(str) {
		switch str[i] {
		case 'F', 'f':
			np := t.pos + t.h * t.step
			if str[i] == 'F' {
				append(&s.segments, Segment{t.pos, np, t.radius, t.radius * 0.92, t.depth})
			}
			t.pos = np
			if cfg.tropism_k != 0 {
				t.h = normalize3(t.h + cfg.tropism * cfg.tropism_k, t.h)
				t.l = normalize3(cross3(t.u, t.h), t.l)
				t.u = cross3(t.h, t.l)
			}
		case '+', '-':
			a := turn(cfg, r, str[i] == '+' ? 1 : -1)
			t.h = rotate_axis(t.h, t.u, a)
			t.l = rotate_axis(t.l, t.u, a)
		case '&', '^':
			a := turn(cfg, r, str[i] == '&' ? 1 : -1)
			t.h = rotate_axis(t.h, t.l, a)
			t.u = rotate_axis(t.u, t.l, a)
		case '\\', '/':
			a := turn(cfg, r, str[i] == '\\' ? 1 : -1)
			t.l = rotate_axis(t.l, t.h, a)
			t.u = rotate_axis(t.u, t.h, a)
		case '|':
			t.h = -t.h
			t.l = -t.l
		case '[':
			append(&stack, t)
			t.depth += 1
		case ']':
			if len(stack) > 0 {
				t = pop(&stack)
			}
		case '!':
			t.radius *= cfg.radius_decay
			t.step *= cfg.step_decay
		case 'L':
			append(&s.leaves, Leaf_Blob{t.pos, cfg.leaf_radius, cfg.leaf_vscale, t.depth})
		}
	}
}
