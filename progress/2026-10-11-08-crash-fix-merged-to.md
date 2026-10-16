2026-10-11 (18): crash fix (merged to main, 2a1d4f1): 250x250 Full
  gens crashed (SIGILL bounds trap). ASan: heap-use-after-free — the
  conditional `defer delete(top_*)` lines sat inside if-blocks, and Odin
  defers run at enclosing-BLOCK end, freeing the arrays instantly. Small
  maps survived by luck (freed memory not yet recycled). Fix: single
  function-scope `defer {}` block with nil guards; audited all other
  defers (all function-scoped, clean). Revalidated everything post-fix:
  corner asserts, 250x250 (67737 bricks, all families incl. CA Steep,
  0 overlaps, deterministic), ASan build clean, GUI smoke clean.
