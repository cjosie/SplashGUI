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
