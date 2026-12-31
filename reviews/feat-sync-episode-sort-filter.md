# Review: `feat/sync-episode-sort-filter`

**Commit:** `039f4485` "Sync episode order and filter across an account's devices"
**Base:** stacked on `feat/default-episode-sort-filter` (`38ab88bf`). This review covers only the diff on top of that branch. See `feat-default-episode-sort-filter.md` for the first commit.
**Scope:** 28 files, +1803/−119, spread across the server (migration, rust-api), the mobile app and the web client.

## Summary

Moves the default and per-podcast episode order and filter from device-local storage to the account.

- **Server:** migration 177 adds nullable `UserSettings.DefaultEpisodeSort/DefaultEpisodeFilter` and `Podcasts.EpisodeSort/EpisodeFilter`. There are three endpoints:
  - `GET /api/data/episode_list_preferences`
  - `PUT` the same path, to set or clear one choice
  - `POST .../import`, which fills only the unset values and silently skips podcasts that aren't the caller's

  Sort and filter values are closed enums. `hidden` is rejected.
- **Mobile:** stays offline-first. The device copy in SharedPreferences is authoritative for rendering. It keeps an "unsent" set of changed choices, imports once per account, then pushes unsent choices and pulls the account state (`EpisodeListSync`). It treats a 404/405 as an older server and keeps working locally.
- **Web:** replaces the localStorage per-podcast keys with a cached server copy (`components/episode_list.rs`) and imports the legacy localStorage choices once per server and user. It adds the two defaults to Playback settings and now remembers the "In progress" filter.

Overall the design is sound and carefully done. The import-only-fills-unset semantics, the per-account wipe on mobile, the "change made while syncing isn't undone" handling (`_unsentNames` re-read inside `applyServer`, and the `CHANGES` counter on web), and older-server compatibility on both clients are all thought through. The issues below are mostly edge cases plus one cross-client inconsistency.

## Verification

| Check | Result |
|---|---|
| `rust-api` integration tests `episode_list::*` on **PostgreSQL, MariaDB, SQLite** (`scripts/integration-tests.sh -- episode_list`) | ✅ 3 tests pass on all three backends |
| `rust-api` unit tests (`cargo test --lib`) | ✅ 441 passed |
| `openapi.json` up to date (`cargo run -- --dump-openapi`, diffed against the committed file) | ✅ identical |
| Mobile `flutter test` (incl. new `episode_list_sync_test.dart`) | ⚠️ not run: Flutter isn't installed here |
| Web `wasm_bindgen_test` / build | ⚠️ not run: the `wasm32` target isn't installed, and a native `cargo check` fails on wasm-only APIs unrelated to this branch |

Running the integration tests started the throwaway containers from `rust-api/tests/docker-compose.yml`. I stopped them afterwards with `scripts/integration-tests.sh down`.

## Findings

### Should fix

1. **Mobile and web disagree on whether old "newest" / "all" choices count.**
   - **Web:** `old_choice` deliberately drops `newest` and `show_all` from localStorage before importing, because those "were its fixed defaults" (commit message, `episode_list.rs:112`).
   - **Mobile:** `toServer()` imports every stored `episode_sort_id_N` / `episode_filter_id_N`, including `'newest'` and `'all'`. Earlier mobile versions saved these whenever the user picked them, and tapping the "All" chip saved `'all'`.

   **Scenario:** a user tapped "All" on many podcasts on their phone at some point. After upgrading, those podcasts are imported into the account as explicit `filter = all` overrides. Setting a default filter of "Unplayed", on the web or on the phone, then has no effect on them on *any* device. The same podcasts touched only on the web would follow the default.

   Fix it on mobile the same way as on web: skip `newest`/`all` in `toServer()` for the first import. Better still, also do the one-time local cleanup suggested in finding 1 of the base branch review, so the local copy agrees with what's imported.

2. **`adopt()` sends legacy URL-keyed choices with PUT, which overwrites, not import, which only fills.**
   `adopt` (`episode_list_preferences.dart:126`) runs every time a podcast page opens. It moves `episode_sort_<urlHash>` / `episode_filter_<urlHash>` to the id key and marks it unsent. The sync loop then sends it with `PUT`, which overwrites the account value. The local `containsKey('episode_..._id_N')` check only protects against values this device already has.

   **Scenario:** device B has an old URL-keyed choice for podcast 5, from an older app version or from before following it. B is offline at app start or hasn't finished its first sync. The user opens podcast 5. B's stale choice then overwrites whatever the user chose for podcast 5 on device A.

   Two related problems:
   - URL-keyed legacy choices are never included in the one-time import (`toServer()` only scans `_id_N` keys). They reach the server only if that podcast's page is opened later, and then as an overwrite.

   **Suggestions:**
   - Run `adopt` for URL keys only when the choice was made on this device *after* import, for example "chosen while not following".
   - Or send adopted values with only-if-unset semantics, by calling `import` with a single podcast instead of `PUT`.

### Minor

3. **A narrow race could leak one account's defaults into another account.**
   In `EpisodeListSync._syncOnce`, `credentials` is captured at the start, but it isn't re-checked between `await preferences.useAccount(account)` and `_service.importEpisodeListPreferences(preferences.toServer())`. `syncAccount` switches `_service`'s credentials immediately. If the account changes during those awaits, the old account's choices are imported with the *new* account's API key. The podcast rows are safe, because the server filters by `userid`, but the defaults are not.

   The window is tiny, since these are SharedPreferences operations, but the fix is one line: `if (credentials != _credentials) return;` before the import. Even safer, give `_syncOnce` its own `PinepodsService` or credentials snapshot instead of the shared, mutable `_service`.

4. **Open podcast pages don't pick up synced changes, and a new device's first page may use stale values.**
   `EpisodeListSync.updates` is only listened to by the Settings widget. `podcast_details.dart` reads the local copy once in `_loadSortPreference`. On a brand-new device, a podcast page opened before the first sync finishes opens with newest/all. This matches the commit message ("The app still opens pages from its own copy"), so it's a conscious choice. Consider listening to `updates` on the podcast page, or awaiting a sync that is already running, with a short timeout, on the first open after sign-in.

5. **The web podcast page can wait on a network round trip before loading episodes.**
   The pref-load effect in `episode_layout.rs` now `await`s `episode_list::episode_lists()`, and the backend episode reload is gated on `prefs_loaded_for_podcast`. Usually `EpisodeListLoader` has already filled the cache, but on a deep link or hard refresh straight to a podcast page, the episode list request now waits for `/episode_list_preferences`, or `/import` on first use. `EpisodeListLoader` and the page can also both call `refresh()` concurrently, which sends two GET or import requests. Imports are idempotent, so this is only wasted traffic. A shared in-flight future in `refresh()` would fix both.

6. **Web: a choice is lost when the cache is missing and the server is old.**
   `choose()` reads `unsupported` from `LOADED`. If `refresh()` errored, there's no cached entry, so `unsupported` stays `false`. The page then sends a PUT to an old server, gets "doesn't keep … yet" and shows an error toast. The choice isn't kept in localStorage either (`keep_here` isn't reached). This is rare, since it needs both a failed load and an old server.

7. **Web: "In progress" together with Unplayed/Played is saved as plain `in_progress`.**
   `filter_from_buttons(Hide, true)` returns `"in_progress"`, so the completed-cycle state is lost on reload. The page loads the list the same way (the test documents "as the list is loaded"), so what the user sees doesn't change. Pressing the completed button while In progress is on still saves `in_progress`, which is a silent no-op as far as persistence goes. This is acceptable, but worth knowing.

8. **Server: the import endpoint runs 1–2 queries per podcast.**
   `import_episode_list_preferences` loops `set_podcast_episode_list` sequentially for every podcast in the body, with no transaction and no size cap. For a device with hundreds of podcast choices that's hundreds of sequential round trips. It runs once per device, so it's acceptable. Wrapping it in a transaction would make it atomic and faster, and a cap on `podcasts.len()` would bound abuse.

9. **Server: `user_has_podcast` + `UPDATE` are two queries where one would do.**
   `set_episode_list_preference` checks ownership and then updates with the same `podcastid AND userid` filter. Using `rows_affected() == 0` → 403 would drop a query and the check-then-act gap. This is a nit.

10. **Server: choices are lost on unsubscribe.**
    The per-podcast choices live on the `Podcasts` row, so unsubscribing and resubscribing (a new `PodcastID`) loses them. Mobile `applyServer` then also clears the local copy. This is probably fine, and it's consistent with other per-podcast settings, but worth stating in release notes if users ask.

11. **Mobile: the sync runs on every connectivity notification.**
    `_onConnectivityChanged` runs `sync()` whenever `ConnectivityService` notifies while online, not only on an offline→online transition. Each run is cheap (a GET, plus PUTs only if there are unsent changes), so this is just extra traffic. Tracking the previous state would make it a true transition.

12. **Mobile: the account key is the raw server string.**
    `_account = '$server|$userId'`. If the stored server URL changes form (a trailing slash, http→https), `useAccount` wipes the local copy. The next sync restores everything from the server, so only unsent offline changes would be lost. This is low impact.

13. **Layering.**
    `lib/services/episode_list_sync.dart` imports `lib/ui/pinepods/episode_list_preferences.dart`, a service depending on a UI file. On the web side, `requests/setting_reqs.rs` imports types from `components/episode_list.rs`. Both work. Moving the preference model (enums, `EpisodeListPreferences`, `EpisodeLists`) to a core/model location would keep the dependency direction clean.

14. **MySQL `VALUES(col)` in `ON DUPLICATE KEY UPDATE`.**
    This is deprecated since MySQL 8.0.20, though it still works and MariaDB supports it. It's consistent with the rest of the codebase (`ask.rs`, `recommendations.rs`, …), so it's not a blocker. Mentioned for completeness.

### Things that look right (checked specifically)

- **Server-side validation:** unknown sorts or filters return 400, `hidden` is rejected, another user's podcast returns 403 on PUT and is silently skipped on import. All of these are covered by integration tests.
- **The SQLite baseline** was updated with the new columns and version `177`, and the migration is idempotent (`the_columns_are_added_to_an_older_database` re-runs it).
- **The `in_progress` ↔ `inProgress` mapping** between server and mobile storage is handled in `_toServer`/`_fromServer`, and the tests cover it.
- **`toServer()` drops values the server wouldn't accept,** so one bad local value can't make the whole import fail with a 422.
- **Account switching on mobile** clears the per-account choices, the unsent set and the imported flag, and a different account never receives the previous one's choices (tested).
- **Web:** the per-server-and-user `episode_list_imported|…` flag in localStorage, and the fallback to localStorage on an older server, behave sensibly.
- **The OpenAPI spec** matches the code.

## Tests

- **Rust:** the three integration tests are good and cover the important semantics: per-user isolation, clearing, refusals leave state unchanged, import-only-fills, other users' podcasts are skipped, and migration re-runs. All pass on all three backends.
- **Mobile:** `episode_list_sync_test.dart` uses an in-memory fake server that mirrors the Rust rules. It covers takeover on a new device, one-time import, offline then later, a change made during a sync, an old server, a refused podcast, account switching, and adoption after following. This is thorough; I couldn't run it here.
- **Mobile contract test:** it exercises the real endpoints when a server is configured.
- **Web:** pure-logic tests for the filter ⇄ buttons mapping, per-podcast precedence and `old_choice`. There's no test of the `refresh`/`choose` cache behavior.
- **Gaps:**
  - finding 1 (legacy `'newest'`/`'all'` on mobile import)
  - finding 2 (`adopt` overwriting the account value)
  - finding 3 (credential switch between `useAccount` and import)

## Verdict

This is a solid, well-tested feature. I'd fix **finding 1** (and its counterpart in the base branch) before merging, because otherwise the headline use case ("set a default filter") silently doesn't apply to many podcasts for long-time mobile users. **Finding 2** and **finding 3** are small changes worth making at the same time. The rest can be follow-ups.

Merge order: `feat/default-episode-sort-filter` first, or merge this branch alone, since it contains the base commit.
