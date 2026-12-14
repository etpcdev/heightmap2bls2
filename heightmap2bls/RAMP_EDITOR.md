# Colour-ramp editor — design note (2026-12-14)

Roadmap P3 colour tools: edit an auto-biome theme's ramp and preview it on
the current heightmap without mutating compiled tables.

## Semantics: session override per theme

- `utils/biome_ramp.odin` keeps a private copy of up to `BIOME_COUNT`
  `Biome_Entry` values plus an active flag per theme. `biome_entry_ptr(i)`
  returns the override when active, else `&BIOME_TABLE[i]`. With no override
  active every read resolves to the compiled entry, so default/off paint
  output is byte-identical (proven: `paint` PNG and `make` .bls hashes
  unchanged vs before the change).
- An override replaces only the ramp colours `r/g/b` (first `e.n` slots,
  n kept from the table); slot count, weights `w`, dominant `sr/sg/sb`
  and companion indices (`hi/st/lo/ridge/valley/flat/shore/snow`) stay from
  the compiled table. `biome_pick`, `biome_pick_cum`, the per-paint cumulative
  weight table and `colorset_fill_theme` read through `biome_entry_ptr`.
- Overrides are session-only (never written to presets or compiled data);
  `Revert to table` clears the theme override and `biome_ramp_override_clear_all`
  clears all. Not persisted, so no preset schema change.

## UI (`gui/ramp_edit.odin`)

- Colour tab → Biome source → `Ramp...` (marked `*` when the theme has an
  active override) opens the modal for the selected theme.
- Swatch row of the theme's `n` ramp slots (click or Left/Right to select),
  selected slot preview + hex + compiled `table #RRGGBB`, R/G/B sliders +
  number boxes (0..255), Prev/Next, `Reset slot` (compiled colour for that
  slot only), `Preview on map`, `Revert to table`, Close/Esc/outside click.
- `Preview on map` commits the buffer as the theme's session override, sets
  the selected biome to the edited theme, and runs the existing async
  Auto-biome paint on the current heightmap (biome layer + texture + status).
  Closing the modal keeps an applied override active for the session; closing
  without Preview discards uncommitted buffer edits.
- Modal input follows the colourset-editor split: frame mouse edges are
  captured at the top and replayed in the modal's single widget pass at the
  end of the frame; Help/other modals and shortcuts are gated while open.

## Proofs

- Headless harness (20 checks): ramp effective round-trip, override pick
  values, compiled table untouched, weights/companions/n preserved, clamped
  theme/n, deterministic override paint, override changes pixels, clear and
  clear-all restore byte-identical table paint.
- Default/off parity: `paint --theme Grasslands --seed 1234` PNG and
  `make --size 128 --seed 1234` .bls byte-identical before/after the change.
- GUI: Xvfb smoke clean; scripted Xvfb click-through opens the modal, Preview
  on map applies the session override and repaints the biome layer (override
  marker + status), Revert and Close work.
