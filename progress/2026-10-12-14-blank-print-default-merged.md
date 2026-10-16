2026-10-12 (27): blank print default (merged to main, 538c11e). User's 2-brick save
  (`slopdev/res/map1.bls`, kept as ground truth — do NOT delete)
  shows the syntax: ground brick `... 0 ModTer/ground 0 0 1 1 1`,
  blank brick `... 0 Letters/-space 0 0 1 1 1`. The `-space` print
  ships in `Print_Letters_Default.zip` (their Add-Ons); required
  enabled for blank, like their hand-made save. `brick_line` takes a
  print (empty = byte-identical double space, classic untouched);
  `Generate_Params.print_name` flows to all 7 ModTer emit sites;
  GUI textbox in the ModTer section defaults heap-cloned
  `Letters/-space` (free-text = future per-biome prints need no new
  plumbing); estimate line-bytes include the print. Panel height kept
  net-zero by dropping two duplicate info lines ("%dx brick…" =
  params step line, "Full autotile…" = preset label). Validated:
  32x32 Full/Layered every brick line carries the print, classic all
  blank, deterministic, seal checker passes (regex taught the print
  field), GUI smoke + panel screenshot (no overlaps, status fits).
  Needs: user in-game confirm, then merge.
