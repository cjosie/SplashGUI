## Known Issues
A list of issues I know about, and if/when they got fixed.

Anyone can add an issue they find as a bullet. When one gets fixed, append a callout to it: `FIXED [patch version] [date]` (e.g. `FIXED v1.6.2 2026-12-07`). 

## The List:
- Session peak tok/s on Status page seems to reset after a while, without requiring an engine start/stop cycle.
  FIXED v1.6.2 2026-12-07 — the "session" maxima were computed over the Status tab's 8-minute
  sample ring, so they decayed as samples evicted. They are now stored scalars, updated per poll
  and reset only at engine start.
- After the Mac sleeps and wakes, the public port (8095) stops accepting connections until the
  app is restarted, while the engine's internal port keeps working.
  FIXED v1.6.2 2026-12-07 — the logging proxy's NWListener had no state handler, so macOS
  tearing it down across a sleep cycle was never noticed or recovered. The listener is now
  watched and rebuilt on failure (backoff 1/2/5/10/30 s, then a note instead of spinning).
- In full-screen mode a slim system toolbar band draws above the app's title-bar strip (with the
  sidebar toggle floating in it); hiddenTitleBar doesn't suppress it there. ACCEPTED 2026-12-08:
  uncommon use case; removing the sidebar toggle did not collapse the band. The strip itself no
  longer vanishes in full-screen (root now respects the top safe area there — see RootView).
- Serve tab content jiggles (oscillates ~1051-wide centered, snaps back) at the minimum window
  width (~1040); the NSWindow frame never moves. Diagnosed 2026-12-11 (historical figures — the
  picker was cut to three clients, OpenCode · Pi · Zed, in session 12): the client segmented
  picker (5 segments then) had a ~558 pt minimum that overflowed its ~547 pt column by 11 pt, so
  every Serve relayout (tab entry, text-field focus) re-centered overflowing content. A candidate
  fix (samplingColumn width → maxWidth) passed a synthetic focus-cycle check but FAILED owner
  eyeball.
  FIXED v1.7.0 2026-12-11: the density pass made Client configs a single full-width column — the
  picker no longer overflows any column, so relayouts have nothing to re-center. Owner confirmed
  at min width.
