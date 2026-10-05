# Real-Time Win Probability

Minute-by-minute win probability for each ongoing fantasy baseball matchup, with a
per-play attribution: for any single play ("Carson Benge singles off Luzardo, +1
Zach / -1 Luke") we report the exact change in win probability it caused.

All code, intermediate data, and outputs for this feature live in this folder.
Source data (ESPN rosters, MLB box-score logs) is read from the main repo's
`data/stats/` and is not duplicated here.

## Folder layout
Scripts are organized by pipeline stage; all data outputs (from every stage)
live together flat under `data/`, since later stages read earlier stages'
output and keeping data flat avoids cross-folder relative paths.
```
real_time_probability/
├── 0_id_crosswalk/       build_id_crosswalk.R
├── 1_pbp_scraper/        scrape_pbp.R, run_full_scrape_2026.R,
│                         run_full_scrape_historical.R, validate_pbp.R
├── 2_score_timeline/     build_timeline.R, player_mismatches_2026.R
├── 3_pitcher_ev/         build_entry_context.R, build_starter_state_stream.R,
│                         fit_qs_cg_models.R, pitcher_ev.R
├── viz/                  viz_timeline.R, viz_week_tabs.R (not a pipeline stage)
└── data/                 every stage's CSV/log/HTML output, flat
```

## Inputs (from main repo)
- `data/stats/<season>/daily_stats_<season>.csv` — ESPN daily rosters: who is
  `in_lineup` for which fantasy `team_id`, by scoring period (day), plus ESPN's own
  applied `points` per player-day (the Stage 2 validation/reconciliation target) and
  `start`/`lineup_id` (start-cap detection). Keyed on ESPN integer `player_id`.
- `data/stats/<season>/mlb_batting_logs.csv`, `mlb_pitching_logs.csv` — scraped MLB
  box-score lines, keyed on MLBAM `mlbam_id`. Used for validation and id matching.
- `data/stats/<season>/schedule_<season>.csv` — per-matchup home/away final totals,
  the Stage 2 validation gate.
- `data/df_start.csv` — matchup-week boundaries (`start_period`..`end_period`),
  start caps.
- `data/red_flags/penalties.csv` — manually-maintained ledger of boundary-day
  start-cap penalty amounts (see Stage 2), keyed on team/matchup/scoring_period_id.

## Pipeline stages
| Stage | Script | Output | Status |
|-------|--------|--------|--------|
| 0. ID crosswalk | `0_id_crosswalk/build_id_crosswalk.R` | `data/id_crosswalk.csv` | **done — 98.4%** |
| 1. Play-by-play scraper | `1_pbp_scraper/scrape_pbp.R` | `data/pbp_{events,moments,pitchers}_<season>.csv` | **done — full 2026 season scraped** |
| 2. Score timeline | `2_score_timeline/build_timeline.R` | `data/timeline_<season>.csv` (2023-2026) | **done — season-wide 2023-2026, 156/156 exact vs ESPN for 2026; back-filled seasons validated loosely (see Stage 4)** |
| 3. In-progress pitcher EV | `3_pitcher_ev/{build_entry_context,build_starter_state_stream,build_reliever_state_stream,fit_qs_cg_models,fit_reliever_outcome_model,pitcher_ev}.R` | `data/pitcher_entry_context_<season>.csv`, `data/{qs,cg_bonus,sho,reliever_outcome}_model.rds` | **done — starter (QS/CG/SHO) and reliever (save/hold/blown_save) EV both built, bulk-guy/opener routing wired (`expected_bulk_guy_points()`)** |
| 4. Win-probability engine (incl. remaining-production projection) | `4_win_prob/{build_production_distributions,build_remaining_opportunity,start_cap,pitcher_projection,win_prob}.R` | `data/{prod_dist_batting,prod_dist_pitching,remaining_pa_table,rest_of_start_table,team_schedule,rp_appearance_rate}.csv`, `data/win_prob_<season>.csv` | **engine done — production distributions, remaining-opportunity models, start-cap handling, Stage 3 EV integration, and the WP engine itself all done; gut-checked clean on a real matchup after fixing 7 real bugs (see Stage 4 section); validation (calibration, CLT-vs-MC) not started** |

### Current status / next up (as of 2026-07-02)
Stages 0-2 done and validated (156/156 team-matchups exact vs ESPN). Stage 3
is now fully built and fully wired: **starter** EV (`P(QS)` GAM,
`P(CG-bonus)`/`P(SHO)` GLMs on `(outs, er, pitch_count, base_state)`) and
**reliever** EV (a two-stage save-situation-gate + 4-class multinomial
outcome model, see below), both fit on 2023-2025 MLB-wide data. (No-hitter/
perfect-game bonuses deliberately not modeled — 6 and 1 example
respectively, too sparse.) The bulk-guy/opener routing (a `mlb_gs == 0`
appearance that crosses the `outs >= 12` threshold switches from the
reliever-style formula to the starter-style QS/CG/SHO formula) is now live
via `pitcher_ev.R::expected_bulk_guy_points()` — the single dispatch
function a caller should use for any `mlb_gs == 0` appearance; it decides
internally which of `expected_pitcher_points()` / `expected_reliever_bonus()`
applies based on live `outs`, so the caller no longer has to pick. **Known,
deliberate simplification** (left as-is — sparse enough not to be worth the
complexity): the switch is exclusive, so an appearance that crosses
`outs >= 12` stops accruing reliever EV even though the real scoring rules
(`build_timeline.R`) sum save/hold/blown_save with qs/cg/sho/javier rather
than treating them as mutually exclusive — confirmed 10 of 217 (2023)
`mlb_gs == 0` appearances that cross `outs >= 12` also earned a real
save/hold. **Next:** Stage 4.

Design decisions locked with the user:
- Build the data layer solid (Stages 0–2, validated against existing totals)
  before any modeling.
- Pitcher end-of-game bonuses (QS, CG, saves) are handled as **probability-aware
  expected value**: a pitcher's live contribution = realized points +
  `sum(bonus * P(bonus | current game state))`, which updates every play. A HR that
  pushes a starter from 3 ER to 4 ER barely moves realized points but craters
  `P(quality start)`, and the WP swing falls out automatically.
- Output is data/CSVs first; Shiny UI deferred until the numbers are validated.
- **Stage 3 is narrowly scoped to in-progress pitcher bonus EV only** —
  `P(bonus | current game state)` for a start already underway. Everything else
  that initially looked like it belonged in "Stage 3" (how many ABs/starts a
  team has left this week, and the chance of a bonus on a start that hasn't
  happened yet) is really an input to Stage 4's Monte Carlo, not a live-state
  model of an in-progress player — it's folded into Stage 4 as an explicit
  sub-step instead of getting its own stage, since projecting remaining
  production has no other consumer. (Revisited and confirmed after finishing
  Stages 0–2: those turned out to be substantial standalone efforts in their
  own right — a from-scratch box-score-exact MLB parser and a from-scratch
  league scoring-rules reconstruction — validating that stage boundaries
  should track "this is genuinely one model/one kind of estimate," not just
  pipeline order.)

## Stage 0 — ID crosswalk (done)
ESPN fantasy uses its own integer player ids (Arraez = 39572), not MLBAM ids
(650333), so a crosswalk is required. The Chadwick register's `key_espn` is a GUID,
not the integer fantasy id, so it does not join. The Smart Fantasy Baseball Player
ID Map (`ESPNID` -> `MLBID`) does.

`build_id_crosswalk.R` resolves **1315 / 1337 (98.4%)** of all ESPN ids ever
rostered:
- **Tier 1 (1274):** SFBB id map, authoritative ESPNID -> MLBID join.
- **Tier 2 (41):** unique cleaned-name match against the MLB game logs, for players
  SFBB has dropped (mostly retired).
- **22 unresolved:** fringe players (recent call-up relievers/prospects) absent from
  both SFBB and the MLB logs. 2026 in-lineup coverage is ~99.8%. To be finished with
  a Tier-3 MLB StatsAPI name search.

`name_agree = FALSE` rows are **not errors** — they are correct SFBB id matches with
nickname/spelling differences (Zack vs Zach Britton, Matt vs Matthew Boyd). The flag
exists only for a human glance.

Output columns (`data/id_crosswalk.csv`): `espn_id, mlbam_id, player, sfbb_name,
match_source, name_agree, resolved`.

Re-run: `Rscript real_time_probability/0_id_crosswalk/build_id_crosswalk.R`

Remaining work: Tier-3 MLB StatsAPI name search
(`statsapi.mlb.com/api/v1/people/search?names=...`) to resolve the last 22, with
`birth_year`/team disambiguation. Optional — does not block Stage 1.

## Stage 1 — Play-by-play scraper (done, full 2026 season scraped)
`scrape_pbp.R`. Pull `statsapi.mlb.com/api/v1.1/game/{gamePk}/feed/live` for every
game on a date. Each play carries a UTC `endTime` (the "minute" of the play), a
discrete `result.event` (Single, Triple, Walk, Strikeout, Hit By Pitch, Stolen Base,
Field Error, ...), `result.rbi`, and batter/pitcher MLBAM ids — all verified present
on real 2026 games.

Convert each play into the same fantasy-point currency already defined in the main
repo's `scrape_mlb_boxscores.R` (hitter weights at lines 104-108, pitcher realized
weights at 189-192). Hitter points are clean and fully per-play (single = +1,
HR = +4, K = -0.5, SB = +1, ...). Pitcher points split into a **realized** part that
accrues per play (outs, K, hits, ER, BB, HBP, WP, balk) and **bonus** parts
(QS/CG/SHO/saves/holds) deferred to Stage 3.

A single play can affect several players (batter singles, a runner scores), so
output is **long, not one wide row per play**, and every row is tied to the *moment*
it belongs to. A **moment** is the unit a win-probability change is modelled on: one
at-bat result, or one mid-AB action (steal / wild pitch / balk / pickoff — each its
own moment with its own timestamp). Two linked tables:

- `data/pbp_events_<season>.csv` — one row per (moment x player x stat):
  `game_id, moment_id, end_time, game_date, mlbam_id, role, stat, n`. `role` in
  {bat, pit, run}; `stat` in {h_1b,h_2b,h_3b,hr,bb,ibb,hbp,sf,sac_bunt,of_assist,
  rbi,run,k,gidp,sb,cs,err,outs,hits_allowed,er,run_allowed,bb_allowed,k_pit,
  hbp_allowed,wp,balk,pickoff}. CI (hitter walk) is applied in Layer 2 from the
  moment event, not stored as a Layer-1 stat. `game_date` is MLB's own
  `officialDate` (see below). `run_allowed` (earned + unearned runs charged to
  the pitcher of record) is a Stage-3 addition, not a scoring stat — it has no
  `scoring_rules.csv` weight, so Stage 2's `weights` join drops it silently;
  `er` (the existing fantasy stat, earned runs only) is unaffected. Reconciled
  against the box score's `pitching.runs` the same as every other stat.
- `data/pbp_moments_<season>.csv` — one row per moment (the viz / WP grain):
  `game_id, moment_uid, moment_id, end_time, game_date, inning, half, batter_id,
  pitcher_id, kind, event, description, on_1b, on_2b, on_3b, home_score,
  away_score, pitch_count`. The last six columns are a **state snapshot as of
  the end of the moment** for Stage 3 (baserunner occupancy by mlbam id or
  `NA` if the base is empty, running score, and the active pitcher's
  cumulative in-game pitch count) — not additive stat counts, so they live as
  plain columns here rather than `pbp_events` rows, and are never joined
  against `scoring_rules.csv` (no weight exists for them, so Stage 2 already
  ignores them by construction). A synthetic `box_score_patch` moment has no
  real in-game state and leaves these `NA`.
- `data/pbp_pitchers_<season>.csv` — one row per (game x pitcher), the raw MLB line
  and role signals needed by the scoring stage: `mlb_gs, outs, ip, batters_faced,
  hits_allowed, runs, er, bb_allowed, hbp_allowed, k_pit, wp, balk, pickoff, cg, sho,
  win, loss, save, hold, blown_save, games_finished, inherited_runners`. Only raw MLB
  signals are captured here; the league's *Game Started* judgment (Bulk Guy / Opener)
  and the start- and relief-appearance caps need a team's starting lineup and roster
  moves, so they are computed in the scoring stage, not Stage 1.
- `data/scoring_rules.csv` — the moment->points map: per-stat weights (joins to
  `pbp_events.stat`), game bonuses (cycle/QS/CG/SHO/no-no/perfect), the three special
  pitcher rules, and the two matchup caps. On the batter side, an intentional walk
  nets +1.5 via a `bb` +1 / `ibb` +0.5 pair (confirmed with the league — both are
  counted, not one discounting the other); on the pitcher side an IBB allowed only
  costs the normal walk penalty (-0.5, not doubled — see the `bb_allowed` note in
  Stage 2). Sac bunt +0.5 and the CI hitter walk are Layer-2 entries.

`moment_uid` is a deterministic key `{game}-{atBatIndex}-{r|aNN}`, stable across
re-scrapes; `moment_id` is its time-ordered integer rank within the game. Points come
from joining `stat` to a single scoring-weights table (kept in one place); a moment's
point swing is the sum of its rows' weighted stats per player.

Also derive a per-game pitcher state stream (running `outs`, `er`, `hits`, `bb`) so
Stage 3 can evaluate bonus probabilities at each moment.

**Reconcile-and-patch (implemented):** every game's parsed stat counts are reconciled
against the official MLB box-score endpoint (`/game/{id}/boxscore`) per player per
stat. The box score is **ground truth for points**, so **no game is ever dropped** —
that would silently remove a roster player's points and permanently skew the matchup
total. Instead, any residual where the parser disagrees with the box score is written
as a synthetic `reconcile` / `box_score_patch` moment (`{game}-recon`, sorted last in
the game) that trues each player's per-stat total up to the official line (patch
`n = official - parsed`). This guarantees matchup totals tie out exactly while keeping
the bulk of the detail attributed to real moments; the unattributed remainder is
isolated in the patch bucket. All mismatches are logged to `pbp_recon_<season>.csv`
and classified (minor `|diff| <= 1` vs structural) so larger divergences can be
investigated, but both are kept and patched. Validated over 40 games
(2026-06-20..22): **40/40 reconcile perfectly, 0 patched cells.** Outs are derived
from `count.outs` deltas (robust to every out type); SB/CS/pickoff are read from
runner movements, keyed on `(runner, eventType)` so a true double steal in one play
(e.g. 2nd then 3rd) counts twice while a genuine duplicate row is deduped; CS and
pickoff-via-caught-stealing are gated on the runner's own `movement.isOut`, since
MLB's feed sometimes tags every runner's movement row in a play with the play's
headline `eventType` even when that specific runner wasn't put out; wild pitches are
read from action playEvents, plus a runner-movement fallback (guarded against
double-counting) for WPs that only show up as an extra-base advance on an unrelated
headline play (e.g. a steal); errors from any `*error*` credit plus catcher's
interference (`c_catcher_interf`, charged to the catcher in the official box score —
Layer 2 reverses the penalty and credits the hitter a walk); `pickoff_error` is an
error not a pickoff; intentional walks add 2 to `bb_allowed` (official
`baseOnBalls` already includes IBBs, matching the box score's own
`baseOnBalls + intentionalWalks` formula for this stat). This Layer-1 doubling is
intentionally kept for box-score fidelity even though Layer 2 caps it back to a
single walk's worth of points for the pitcher (see Stage 2).

**Full-season run (2026-03-25..06-29, 1266 unique games):** 1266/1266 processed,
0 failed. 91 stat-cells patched across 72 games (70 minor, 2 structural), out of
~206k events written — a 99.96% exact-match rate at the cell level; every game's
totals tie out via the patch regardless. The 2 structural games (825022: a walk +
a wild pitch attributed to the wrong pitcher in a mid-PA reliever swap; 822966:
2 extra pickoffs credited to one pitcher) are accepted as residual attribution
edges, not chased further — both are isolated, patched, and don't affect point
totals. `scrape_pbp()` shows a live progress bar (`progress` package) while running.

Two additional bugs were caught during Stage 2 validation and fixed here:
- **Duplicate game:** MLB's schedule endpoint can list the same `gamePk` under more
  than one date query (seen once all season: 824912, a Braves @ Giants game), which
  scraped and double-counted it. `scrape_pbp()` now dedupes `game_ids` before
  scraping.
- **Wrong calendar day for night games:** truncating a play's UTC `end_time` to a
  date is wrong whenever a game starts before local midnight but after UTC midnight
  (e.g. a 9:20pm ET first pitch produces `end_time`s past `T00:00Z`) — this silently
  shifted some plays to the next day's roster join. Fixed by capturing MLB's own
  `officialDate` per game (`game_date`) in Stage 1 and propagating it through
  `pbp_events`, `pbp_moments`, and `pbp_pitchers`, so nothing downstream re-derives
  the date from a timestamp.

Operational note: same-day official box scores get revised for a day or two after a
game (errors, interference calls). Scrape finalized data; expect tiny drift on fresh
games.

**Stage-3 state fields added (baserunners, score, pitch count, `run_allowed`):**
`postOnFirst/Second/Third` (MLB's own end-of-play base-occupancy fields),
`result.homeScore`/`awayScore`, and a per-pitcher running pitch count are
captured directly off each play — no reconstruction from scratch needed, all
three already exist on the raw feed's `matchup`/`result` objects. Pitch count
needed real accumulation logic, since `playEvents[].pitchNumber` resets to 1
each new at-bat (it's "pitch N of this at-bat," not cumulative) — summed here
across at-bats per pitcher id, correctly carrying over a mid-inning pitching
change. Verified against a real box score's official `numberOfPitches` field
(Dylan Cease, 2026-06-15: 108 pitches, exact match) and sanity-checked over a
3-day subset (313 pitcher-games: SP pitch counts topped out 94-108, matching
real-world starter workloads; a "reliever" (`gamesStarted == 0`) topping the
list at 94 pitches turned out to be Robbie Ray's opener/bulk outing for SF —
6.3 IP, 23 BF, 8 K, 0 ER — not a bug, just the bulk-guy case the Javier Rule
already exists to handle). **Bug caught during this check and fixed:**
indexing an unset name on a plain named numeric vector in R returns `NA`, not
`NULL`, so the original `%||% 0L` first-appearance guard silently failed and
left every pitcher's pitch count `NA` from their *second* plate appearance
onward — only the very first pitcher of the game (whose running total started
from an actually-empty vector) came out non-`NA`. Fixed with an explicit
`is.na()` check; also guarded the pitcher-id lookup key itself against
`matchup.pitcher.id` being `NULL` on a rare play (would otherwise make the
vector index/assign silently length-zero and error). `run_allowed` (earned +
unearned runs charged to the pitcher of record) was added the same way
`er` already was, reconciled against the box score's `pitching.runs` — full
match on the 3-day validation subset (348 `run` events, 348 `run_allowed`
events, 0 reconciliation patches needed).

## Scoring rules — Layer 1 (official) vs Layer 2 (league points)
The league's scoring diverges from the official MLB box score not just in point
weights but occasionally at the **stat level**. To keep the reconciliation a
trustworthy correctness check, the pipeline is split:

- **Layer 1 (parser, Stage 1):** faithful to the *official* box score; this is what
  reconciles. It records official stats exactly (e.g. catcher's interference is the
  catcher's official error).
- **Layer 2 (scoring → points):** applies *league rules*, reading each moment's
  `event` type to override or re-credit the official stats. Validated against ESPN
  point totals in Stage 2 (not against the box score).

### Layer 2 batting rules
- Standard weights: 1B +1, 2B +2, 3B +3, HR +4, BB +1, IBB +0.5 (nets +1.5 with the
  BB it's paired with — confirmed with the league: an intentional walk counts as
  BOTH a walk and a separate intentional-walk bonus, not one discounting the other),
  HBP +0.5, R +1, RBI +1, SB +1, K -0.5, CS -1, GIDP -1, E -1, cycle +10.
- **Catcher's interference** -> hitter +1 (scored as a walk); pitcher unaffected;
  **no fielder penalized** (the catcher's official CI error is dropped in Layer 2).
- **Reached on error** -> hitter gets nothing (already Layer-1 correct). A single
  with an extra base taken on an error is still a single (extra base = fielder error).
- **Defensive indifference** -> not a stolen base (already Layer-1 correct).
- **Sac bunt and sac fly** -> hitter +0.5 for either (both implemented in Stage 2's
  scoring weights; neither is in `scrape_mlb_boxscores.R`'s official-box-score
  formula, which scores sac flies as 0 and doesn't score sac bunts at all).
- **Pitcher's own fielding/throwing error** -> exempt from the -1 error penalty
  (unlike a position player's error). Layer 1 still records it against the pitcher
  to match the official box score; Layer 2 zeroes the point impact when the errant
  fielder was pitching that game (Stage 2's `build_timeline.R`).
- **Outfield assist** -> hitter +1, via the unambiguous `f_assist_of` runner-credit
  code (distinct from the box score's combined infield+outfield `assists` total,
  which can't be split reliably). Not reconciled against the box score for this
  reason -- it's a Layer-1 addition beyond what the box score cleanly exposes.
- **Pitcher HBP** -> hurts the pitcher (negative); recorded as `hbp_allowed`, distinct
  from hits (the old `scrape_mlb_boxscores.R` `hbp = hits` line was a bug).

### Layer 2 pitcher rules
Realized: outs +1, K +1, hit -1, ER -2, BB -0.5, HBP -0.5, WP -0.5, balk -1,
pickoff +1 (includes pickoff-caught-stealing plays, confirmed against the season's
full data); bonuses: QS +5, CG +5, SHO +5, no-hitter +18, perfect game +27,
save +3, hold +2, blown save -2. An intentional walk allowed costs only the
normal -0.5 walk penalty, capped from Layer 1's doubled `bb_allowed` count (see
Stage 1) — confirmed with the league this is NOT symmetric with the batter's
side, where an IBB nets +1.5 (both the walk and the IBB bonus count). Plus three
**game-state-dependent** rules
(the biggest swings, from `daily_stats.R`) — each needs per-game **starter/relief
role**, **outs**, **ER**, and **CG designation**, so Stage 1 must capture pitcher role
and CG from the box score, not just play stats:

- **Christian Javier rule:** a non-starter (`gamesStarted == 0`) who throws a
  quality-start line (>= 18 outs, <= 3 ER) gets +5 (the QS bonus ESPN denies
  non-starters — the bulk reliever behind an opener).
- **Yu Darvish rule:** >= 27 outs (9+ IP) but not credited a complete game gets +5
  (CG bonus), and another +5 if 0 ER (shutout); the line is then treated as a CG.
- **CG rule:** a complete game of <= 21 outs (<= 7 IP, e.g. rain-shortened or a
  7-inning doubleheader) loses the CG bonus (-5).

These three are exactly the lumpy bonuses Stage 3 models the live probability of:
e.g. a HR that pushes a starter from 3 ER to 4 ER craters `P(quality start)`, and a
pitcher cruising toward 27 outs has rising `P(Yu Darvish bonus)`.

## Stage 2 — Score timeline (done, season-wide, 156/156 exact vs ESPN)
`build_timeline.R`. Joins Stage 1 plays -> `id_crosswalk` (mlbam -> espn) -> daily
rosters (`in_lineup`, `team_id`, `lineup_id`, keyed on `game_date`) ->
`scoring_rules.csv` (stat -> points) -> per-moment points -> running team total,
plus per-game pitcher bonuses from `pbp_pitchers`. Runs across **every matchup with
complete PBP coverage** (currently matchup_ids 1-13; later matchups are skipped
automatically as their date range runs past the latest scraped PBP date, so a
re-scrape picks up more matchups without code changes).

Realized per-play points and pitcher game bonuses (QS/CG/SHO/save/hold/blown-save,
plus the 3 special rules — see above) are computed as separate synthetic "moment"
rows so every point swing carries a `stat` (machine key, e.g. `hr`, `qs`,
`javier_rule`) and `category` (human label, e.g. "Home Run", "Quality Start") —
a home run is 3 clearly-labeled rows (HR +4, RBI, R), not 3 identical-looking ones.
Bonuses are timestamped at the pitcher's last real play of that game so they land
correctly in the running timeline. A cycle (single+double+triple+HR in one game)
gets its own +10 bonus row, timestamped at the moment the 4th hit type is first
completed (not the player's last hit of the game overall, since he may extend with
another single/double after completing it).

**Start-cap handling:** once a team's cumulative starts in a matchup cross its
`start_cap` (`data/df_start.csv`), ESPN zeroes that starter's points entirely for
every start after the crossing point (confirmed against real data — not a pro-rated
skim, a hard zero). Detected directly from ESPN's own daily `start` flag going
`FALSE` on a day with real MLB start production, restricted to the true SP slot
(`lineup_id == 14`) so an "opener" rostered in the RP slot (`lineup_id == 15`,
exempt from the cap by league rule even though his box score line looks like a
real start) isn't wrongly zeroed. The single day a team's starts actually *cross*
the cap gets a pro-rated reduction instead (when multiple starters land on that
exact day) — that averaging formula isn't re-derived here; `data/red_flags/
penalties.csv` is a manually-maintained ledger of these boundary-day amounts,
subtracted from the matchup's final total. RP-cap overages
(`data/red_flags/rp_penalties.csv`) are handled the same way when present; empty
for 2026 so far.

**Reconciliation patch:** any remaining player-day gap against ESPN's own
`daily_stats` total — late MLB stat corrections that landed outside ESPN's 7-day
edit window (confirmed several times: an earned-run reversal, a hits-allowed
correction, an unearned-HR reversal), or rare parser edge cases (a mid-at-bat
pickoff immediately followed by a strikeout in the same at-bat mis-attributing one
out's timestamp) — is patched with a synthetic `recon` moment at the end of that
player's day, mirroring Stage 1's own reconcile-and-patch design. This keeps every
correction visible and auditable in the timeline itself (`event == 'recon'`)
instead of only living in a final-total comparison, since Stage 3/4 consume the
per-moment timeline directly. `data/player_mismatches_2026.R` regenerates a
pre-patch mismatch list (player, matchup, exact date(s), size of gap) for manual
spot-checking against ESPN.

**Validation gate:** each team's final `running_team_total` per matchup must match
`schedule_2026.csv`. **Result: 156/156 team-matchups match exactly** (13 matchups
x 12 teams), mean and max gap both 0. Also spot-checked mid-week (not just final
totals): a specific pitcher's single-game line and a matchup's running total at a
random mid-week checkpoint were independently confirmed against ESPN's live app.

Chasing this down surfaced several real bugs along the way:

| gap found | root cause | fix |
|---|---|---|
| Pitcher bonuses (~28-40 pts/team) | not implemented yet | added QS/CG/SHO/save/hold/blown-save + the 3 special rules from `pbp_pitchers` |
| Outfield assist (+1) invisible | box score's `assists` mixes IF+OF, can't split | detect via the unambiguous `f_assist_of` runner-credit code (new Layer-1 stat `of_assist`) |
| Pitcher's own error penalized -1 | league exempts pitchers from their own fielding errors | Layer 2 zeroes `err` points when the errant fielder was pitching that game |
| Sac fly scored as 0 | wrong assumption — league scores sac fly same as sac bunt (+0.5) | corrected `scoring_rules.csv`: `sf = 0.5` |
| Two-way player (Ohtani) double-counted stats | `week_events` didn't gate a play's role against the player's actual roster slot that day | filter `role` against `pitcher`/`batter` per `(espn_id, game_date)` |
| Team with heavy start-cap overage off by ~200 pts | fully explained by the Ohtani fix above, not a cap bug | (no separate fix needed once Ohtani gating was correct) |
| Cycle bonus (+10) missing | `weights` join only covers `per_occurrence` stats, cycle is a `game_bonus` | detect directly from a game's hit-type mix, timestamped at completion |
| Intentional walks off by exactly 1.0/IBB league-wide (109-218 pt exposure, checked, flipped 0 matchups) | wrong assumption — an IBB nets +1.5, not +0.5 (both the walk and the IBB bonus count) | corrected `scoring_rules.csv`: `ibb = +0.5` (paired with `bb = +1`) |
| Pitcher IBB-allowed off by -0.5 | Layer 1 doubles `bb_allowed` for an IBB to match the box score; league doesn't score it doubled | Layer 2 caps `bb_allowed`'s effective count at 1 per moment |
| Start-cap boundary-day residuals | the averaging formula for a multi-starter cap-crossing day wasn't derived | absorbed by the reconciliation patch above, or the manual `penalties.csv` ledger |
| A handful of isolated player-days | late MLB stat corrections outside ESPN's 7-day edit window (verified — our parser matched MLB's current record in each case) | absorbed by the reconciliation patch; not a parser bug |

Output columns (`data/timeline_2026.csv`): `matchup_id, team_id, end_time,
game_date, mlbam_id, espn_id, player, stat, category, event, description,
moment_points, running_team_total`. `data/validation_2026.csv` is the per-team-
matchup comparison against ESPN (should now be all zeros); `data/
player_mismatches_2026.csv` is the pre-patch player-level mismatch list.

### Quick-and-dirty visualization
`viz_timeline.R` — not a pipeline stage, just a sanity-check/shareable view of
Stage 2's output for one matchup at a time. Renders an interactive `plotly`
step-chart of both teams' `running_team_total` with hover detail (player, stat
category, points, play description) per moment.
Run `Rscript real_time_probability/viz/viz_timeline.R <matchup_id>` (defaults to
the lowest covered matchup); writes `data/timeline_matchup{id}_viz.html`.

The x-axis is a **shared sequence index across both teams' moments combined**
(ranked by real time), not wall-clock time — plotting against real time left huge
flat stretches overnight and between games that squeezed all the actual action into
thin slivers. Every step now gets equal horizontal space regardless of how much
real time passed; day boundaries are kept as x-axis tick labels for orientation.

Requires `plotly`, `htmlwidgets`, and `pandoc` (for the self-contained single-file
HTML output — installed via `winget install --id JohnMacFarlane.Pandoc`). If
`pandoc` isn't yet on `PATH` in a given shell (e.g. right after install), set
`RSTUDIO_PANDOC` to its install dir before running:
```powershell
$env:RSTUDIO_PANDOC = "$env:LOCALAPPDATA\Pandoc"
Rscript real_time_probability/viz/viz_timeline.R
```

### Whole-week tabbed visualization
`viz_week_tabs.R` — same idea as `viz_timeline.R`, but for an entire fantasy
"week" (one `matchup_id`) at once: a matchup_id is actually 6 simultaneous
head-to-head games (one per team pair), so this bundles all 6 into a single
self-contained HTML file with one browser tab per game (`bslib::navset_tab`).
Run `Rscript real_time_probability/viz/viz_week_tabs.R <matchup_id>` (defaults to
the lowest covered matchup); writes `data/timeline_matchup{id}_tabs.html`.
Charts are rendered taller (750px) than the single-matchup version for more
vertical spread.

**Event grouping:** a single real play is often split across several timeline
rows (a 3-run HR is separate HR/RBI/RBI/RBI/R/R/R rows; a strikeout can credit
both the batter and the pitcher). Rather than one dot per row, rows are grouped
back into one plotted point per play — keyed on `(team_id, end_time,
description)` — with every involved player's stat line listed in one combined,
bolded tooltip (e.g. hovering a strikeout shows both **Sal Stewart**: Strikeout
(batter) (-0.5) and **Nolan McLean**: Strikeout (pitcher) (+1.0) together).
This only merges players who share a fantasy **team** — a play whose players
split across both rosters (e.g. a GIDP, where the batter and the opposing
pitcher are usually on different teams) still gets one dot per team, since each
team's line is its own independent running total and the two teams can't share
a single point on the plot.

**Self-contained bundling caveat:** `bslib::navset_tab` + `htmltools::save_html()`
always writes a separate `lib/` dependency folder next to the HTML rather than
inlining it — opening the bare `.html` on its own (without that folder) shows a
blank page. Two more direct fixes were tried and rejected:
- A plain `pandoc` HTML→HTML round-trip strips arbitrary `<script>` blocks
  (pandoc's HTML reader isn't built for passing through raw script content),
  leaving empty widget divs.
- `htmlwidgets:::pandoc_self_contained_html` (what `saveWidget(selfcontained =
  TRUE)` uses internally) is built for a narrower single-widget input shape —
  on a full `navset_tab` document it wrapped the real page as escaped *text*
  inside a second document, so the browser displayed raw markup instead of
  rendering it.

The fix that works: manually inline every `lib/` dependency by reading each
linked file's bytes and substituting them directly into the HTML (`<script
src=...>` → inline `<script>`, `<link href=...css>` → inline `<style>`,
anything binary like fonts → a base64 `data:` URI), using literal (`fixed()`)
string matching rather than regex built from the (version-numbered, regex-
unsafe) file paths.

## Stage 3 — In-progress pitcher EV model (done)
`pitcher_ev.R`. Scope: an **already-started** pitcher's live contribution is
realized points (Stage 1) plus the expected value of not-yet-locked bonuses,
conditioned on his *current* game state. (Projecting bonus-chance for a
not-yet-started remaining outing this week is a different estimate, folded into
Stage 4 instead — see below.)

```
starters: pitcher_points(state) = realized(state)
                      + 5 * P(quality_start | outs, er, pitch_count, base_state)  # if still active
                      + 5 * P(cg_bonus | ...)                                     # if still active
                      + 5 * P(shutout | ...)                                      # if still active

relievers: reliever_bonus(state) = 0                                    # if not a save situation
                      = 3*P(save) + 2*P(hold) - 2*P(blown_save)         # if a save situation, still active
             | entry_inning, entry_margin, entry_outs, entry_base_state (fixed at entry)
             , outs_since_entry, runs_since_entry, base_state (live, since entry)
```

**Which bonuses are modeled, and why the line falls where it does** (counts
are positives across 2023-2025, 14,568 starter-games / 328,645 state-rows):
QS (5,112) and CG-bonus (87) and shutout (52) are each modeled. No-hitter
(6) and perfect game (1) are **not** — 6 positives can't support a
conditional estimate and 1 is a single data point, so they're left out of EV
entirely rather than guessed at. The shutout was added after the user pointed
out it's a big, capturable swing (a 9-inning shutout stacks QS +5, CG +5, and
SHO +5 = 15 bonus points) that's highly conditional on state — and at 52
positives it clears the same bar CG-bonus already did.

**QS: done.** `3_pitcher_ev/build_starter_state_stream.R` replays every
starter appearance's moment stream (2023-2025) into one row per `(game,
pitcher, moment)` giving the running `(outs, er, pitch_count, base_state)`
state at that point, labeled with the appearance's eventual QS and CG-bonus
outcome (328,645 state rows across 14,568 starter appearances).
`3_pitcher_ev/fit_qs_cg_models.R` fits `P(QS | outs, er, pitch_count,
base_state)` as a **GAM** (`mgcv::bam`): `te(outs, er)` (a smooth 2D surface —
the QS threshold couples outs and er, need `outs>=18` AND `er<=3`, and the
outs relationship is sharply nonlinear around 18) `+ s(pitch_count)` (labored
high pitch counts at low innings signal a coming removal) `+ s(outs,
by=base_state) + base_state`. Output: `data/qs_model.rds`.

**Why a GAM, not the empirical grid it started as.** The first cut binned
`(outs, er, pitch_count, base_state)` and took raw per-cell rates with a
coarse `(outs, er)` fallback for cells under 30 observations. That fallback
**silently dropped base_state (and pitch count) in exactly the sparse,
high-leverage cells where they matter most**: e.g. `(18 outs, 3 er, ~100
pitches, bases loaded)` has only n=2-3 historical examples, so the grid
returned the bases-EMPTY-dominated `(18, 3)` marginal (~0.85) for the loaded
case too — badly wrong, since a starter who leaves with the bases loaded is
still charged any inherited runners who score (they can push his OWN earned
runs past 3 and undo the QS). A GAM borrows strength across nearby states by
construction, so base_state still exerts its effect where the exact cell is
thin. Crucially base_state enters as `s(outs, by=base_state)`, **not** a flat
additive shift: the *impact* of runners on base depends heavily on how close
to 18 outs the pitcher is (loaded bases at 12 outs barely moves QS odds —
lots of game left either way — but at 18 outs, right at the threshold, it's
the whole ballgame). Verified on the held-out 20%: at `(18, 3, 100)` the
by-smooth gives **loaded 0.28 vs empty 0.80** (sensible), where a flat
additive base_state shift gave 0.50 vs 0.65 (too weak) and the empirical grid
gave ~0.85 for both (wrong); all three calibrate about equally well *overall*
(weighted mean |pred−realized| ≈ 0.007), so the difference only shows up in
these sparse high-leverage cells — which is exactly where a live WP tool needs
it right.

`base_state` was added after spot-checking flagged that `(18 outs, 3 er, 100
pitches)` should not read the same with the bases loaded as with them empty.
It's encoded as a compact string (`"empty"`, `"1"`, `"2"`, `"3"`, `"1_2"`,
`"1_3"`, `"2_3"`, `"1_2_3"`) from `on_1b/on_2b/on_3b`. Note: bases-empty is
`"empty"`, deliberately **not** an empty string — `write_csv`/`read_csv`
round-trips a genuinely-empty string field as a blank CSV line that `vroom`
silently drops as skippable (confirmed directly: a 3-row frame with one `""`
value came back with 2 rows), so a non-empty sentinel is required.

This is what makes a mid-game home run swing the model correctly: a solo HR that
takes a starter from 3 ER to 4 ER costs ~3 realized points but also drops
`P(QS)` from ~0.7 to near 0, erasing ~3.5 expected points on top — a far bigger swing
than the same HR at 1 ER. The WP delta in Stage 4 picks this up automatically.

**`(outs, er, pitch_count, base_state)` is the starter state.** Pitch count
is included (managers pull starters near ~100 pitches regardless of results, a
signal `(outs, er)` alone can't see); base_state is included because runners
on base can retroactively change the QS outcome (see above). Deliberately
excluded: a score-differential dimension and batters-faced (largely redundant
with outs + hits + walks + errors already in scope). The historical `P(QS | state)` estimate already implicitly bakes in
real removal behavior at each state, since a pitcher who *was* pulled early at
that state is already counted as a non-QS outcome there — the model can't
explain *why* a given start was cut short beyond pitch count, but it doesn't
need to in order to produce a calibrated average EV. Revisit score
differential only if validation shows the grid under/over-shoots in some
regime (e.g. systematically wrong during blowouts).

**Relievers need a genuinely different model, not a formula tweak.** A save/
hold/blown-save is decided by MLB's own official entry-situation rules (lead
size, inning, runners on when the pitcher enters), not by anything like
`(outs, er)` continuing to accrue — so this needs its own state: score
differential, inning, outs, and baserunners **at the moment of entry**. Full
entry-context model, not a coarse in-a-save-situation flag — reliever
appearances are common enough, and save/hold points material enough, that a
coarse version would leave a visible gap. Output is scoped to **the current
appearance only** — "given this reliever just entered under these conditions,
what's his EV for the rest of *this* outing" — not a per-week aggregate; how
many more times a reliever pitches this week is a Stage 4 question (see
below), which calls this same per-appearance model once per projected future
outing.

**Bulk guys/openers force a per-appearance EV-formula routing decision, not
just a reliever feature.** ESPN's own Javier Rule already scores a
`gamesStarted == 0` pitcher who racks up a QS-shaped line (>= 18 outs, <= 3 ER)
as a de facto starter — this isn't hypothetical, it happens routinely (e.g.
Robbie Ray, 2026-06-15, `mlb_gs = 0`, 6.3 IP / 94 pitches / 8 K / 0 ER as an
opener for SF). So a single in-progress relief appearance can be worth
evaluating under **either** the starter-style bonus-EV formula (QS/CG/SHO) or
the reliever-style save/hold/blown-save formula, and Stage 3 has to decide
which one applies *live*, not assume "reliever" means "save-context" for the
whole appearance. Decided and **implemented** (`pitcher_ev.R::
expected_bulk_guy_points()`): route **dynamically** as the appearance
progresses — start every `gamesStarted == 0` appearance on the
reliever-style formula (`expected_reliever_bonus()`, gated by
`is_save_situation()` on his entry context exactly as for a true reliever —
a true opener's entry margin is always 0 with the bases empty, so this
naturally contributes EV 0 for him and only matters for a bulk guy who
relieved into a live save/hold situation before eventually crossing 12
outs), then switch **permanently and exclusively** to the starter-style
formula (`expected_pitcher_points()`) once live `outs` crosses 12 — the same
bound already used for `relief_start` detection in Stage 2. This is a known
simplification: the real scoring rules (`build_timeline.R`'s `bonus_points`)
sum save/hold/blown_save together WITH qs/cg/sho/javier rather than treating
them as mutually exclusive, and a real `mlb_gs == 0` appearance can
occasionally earn both in one outing (confirmed against 2023 data: 10 of 217
`mlb_gs == 0` appearances that cross `outs >= 12` also earned a real
save/hold, e.g. Tyler Wells, game 718726, 15 outs, credited a hold). Decided
to leave this uncaptured rather than add complexity for it — the overlap is
sparse enough (10/217) not to be worth summing both EVs past the threshold.
Rejected: routing once
at entry by whether the appearance began at the game's first pitch — that
requires guessing in advance whether a given reliever is a true opener/bulk
guy or a fireman who happens to be first up, which isn't actually knowable
at entry; the progressive/threshold approach lets the model react to what
the appearance is actually turning into. This is also why `outs` and the
`pitch_count` field (see Stage 1) both need to be live inputs to Stage 3's
routing logic, not just to the reliever entry-context state. No retraining
was needed for this: the starter QS/CG/SHO models are a function of game
state `(outs, er, pitch_count, base_state)` only, not of who's pitching, so
the same fitted models apply unchanged past the 12-out crossing — this
mirrors `build_timeline.R`'s own `javier_bonus` logic, which uses the exact
same `qs = outs>=18 & er<=3` definition gated by `relief_start` instead of
`!relief_start`.

**Reliever entry-context builder (done): `3_pitcher_ev/build_entry_context.R`.**
Reads `pbp_moments`/`pbp_events`/`pbp_pitchers`, writes
`data/pitcher_entry_context_<season>.csv` — one row per true relief
appearance (`mlb_gs == 0` in the box score; a starter's own "entry" is always
the same 0-0/0-out/bases-empty state and carries no modeling question, so
starters are excluded) with the score margin, inning/half, within-half-inning
outs, and baserunners **at the moment he entered**, not his own first-play
result.

The key subtlety: `pbp_moments`' `on_1b/on_2b/on_3b`/`home_score`/
`away_score` columns are "state as of the END of this moment" snapshots (see
Stage 1), so a new pitcher's own first moment already reflects the outcome of
the first batter *he* faced — not what he walked into. The state he inherited
is the **prior moment's** state, found by detecting the first moment where
`pitcher_id` changes within a game and reading the row immediately before it.
This one mechanism (ordering moments by `moment_id` within game and taking
`lag()`) correctly covers both the common case (a clean between-innings
substitution, where the prior moment is simply the last out of the other
half and bases are naturally empty) and a genuine mid-inning substitution
(where the prior moment carries real inherited runners) with no
special-casing between them — verified directly: Clayton Beeter entering
game 822717 in the 7th with runners on 547180/656941/607208 (bases loaded, 1
out, up 2) matches byte-for-byte against the raw moment stream inspected by
hand while designing this.

`entry_margin` is the entering pitcher's own team's score minus the
opponent's (positive = leading), derived from `entry_half` — the home team's
pitcher is always on the mound in the top half (visitor bats first) and vice
versa, so half-inning alone determines which score to subtract from which,
no separate team-id join needed. Validated against real save-credited
appearances: of 8178 reliever appearances captured (8179 total minus 1 with
no derivable prior moment — the same `825022` game already flagged in Stage
1 as a structural reconciliation edge case, a mid-PA reliever swap with a
walk/wild-pitch attributed to the wrong pitcher), save situations cluster
where expected (9th inning, 0-2 outs, margin 1-3), with a real long tail of
margin 4-7 in the 6th-9th explained by MLB's official save rule's "tying run
on base/at bat/on-deck" clause, which permits a save credit at any lead size
under that condition — not a data bug.

**Reliever outcome model (done): `3_pitcher_ev/build_reliever_state_stream.R`
+ `fit_reliever_outcome_model.R`.** Two-stage design, not one flat model:

1. **Save-situation gate (deterministic, not fitted).** MLB Rule 9.19(d)'s
   entry conditions: enters with a lead of 1-3 runs, OR enters with the
   potential tying run on base/at bat/on deck (`entry_margin <= runners_on +
   2`, since "at bat or on deck" means one of the next two batters — a
   documented, exact reading of the rule, not an approximation). The
   duration-based clause ("pitches >= 3 innings" regardless of lead) can't be
   evaluated from entry state alone and is deliberately omitted. Validated
   against 3 seasons of real outcomes: covers **99.1%** of actual save/hold/
   blown_save appearances. No model is fit for this split — it would just
   re-derive a known rule while diluting the real save/hold/blown_save signal
   with a class ("not a situation," ~69% of all reliever appearances) whose
   membership is almost entirely unrelated to in-game skill or luck.
2. **Outcome model**, fit only on situation-gated appearances: a 4-class
   multinomial logistic regression (`nnet::multinom`) — **save / hold /
   blown_save / no_decision** — conditioned on entry context (fixed) plus
   live state since entry (outs recorded, runs scored while HE was pitching,
   current baserunners).

**Why a 5th outcome class (`no_decision`), not just save/hold/blown_save.**
A reliever can enter a real save situation and walk away with none of the
three official MLB stats — this isn't a data gap, it's confirmed against a
real, user-verified game log: **Joe Mantiply** (2023-08-14, ARI@COL) entered
up 2 in the bottom 8th and allowed three straight singles (bases loaded, 0
outs) before being pulled for Scott McGough, who then let all three
inherited runners score. Mantiply is charged the 3 runs/ER and the loss
(via `responsiblePitcher`, the same rule discussed below), but gets **no**
blown save, because — like the save rule itself — a blown save requires the
run to score while *that pitcher* is the active pitcher; those runs scored
on McGough's watch, not Mantiply's. This is directly visible in the state
stream: Mantiply's own `runs_since_entry` stays at 0 across all 3 of his
moments even as his `base_state` deteriorates from `"1"` → `"1_2"` →
`"1_2_3"` — a real, learnable pre-disaster pattern, not noise. `no_decision`
appearances are ~2.1% of all reliever appearances (~7% of situation-gated
ones); an entry that never meets the situation gate at all is `"none"`
(~69% of all reliever appearances) and is not part of the fitted model.

**`runs_since_entry` uses the moment's ACTIVE pitcher, not
`run_allowed`'s `responsiblePitcher` attribution — these are two genuinely
different, both-correct MLB concepts.** `er`/`run_allowed` (the box-score
pitching line) charge the pitcher who put a runner *on base*, even after a
pitching change, so a reliever isn't unfairly charged an "earned" run for
someone else's baserunner. `save`/`hold`/`blown_save` are about who is
*actually pitching* when a run scores, full stop, regardless of who put the
runner on. These can charge **different pitchers for the same run** — caught
via a second real, user-verified example: **Jake Diekman** (2023-03-31,
CWS@HOU) entered with the bases loaded (inherited from Kendall Graveman) and
immediately allowed a 3-run double on his first batter faced. The box score
charges those 3 runs/ER to **Graveman** (responsible for the baserunners) —
Diekman's own official line shows only 1 run/ER, from a separate play — but
Diekman is charged the **blown save**, because those 3 runs scored while
*he* was pitching. Using `run_allowed` for `runs_since_entry` would have
shown 0 runs through the play that actually blew the save — exactly
backwards. Fixed by joining `run` events (attributed to the scoring runner,
not a pitcher) to `pbp_moments.pitcher_id` at that same `moment_id`.
Verified: Diekman's `runs_since_entry` correctly reads 3 starting from his
very first moment.

**A related bug this surfaced and fixed in both reliever and starter
streams:** grouping accumulator events by `moment_id` alone (not also
`mlbam_id`) silently mis-attributes stats when a pitching change lands on
the same play as a scoring event — a single moment can carry stat rows for
two different pitchers at once. Caught via **Ryan Yarbrough** (2023-04-01,
game 718751), who entered mid-play on a sac fly that scored an *inherited*
runner charged to the *previous* pitcher; grouping by `moment_id` alone
attributed that run to Yarbrough too. Fixed by grouping/joining on
`(moment_id, mlbam_id)` everywhere a per-pitcher running total is
accumulated — this affected `build_starter_state_stream.R`'s `outs`/`er`
tracking too (277 moments/season have `er` split across >1 pitcher, mostly
inherited-runner scoring), so both were fixed and the starter models
re-fit (base rates unchanged, since this only affects intermediate state
rows, not the final outcome labels sourced from `pbp_pitchers`).

**Interaction terms, found by direct comparison, not assumed.** A flat
additive multinomial showed real mid-probability miscalibration (e.g.
predicted 0.28 vs realized 0.12 in one `P(hold)` bin). Tested several
candidate interactions on held-out calibration error; two were kept:
- `entry_margin:runs_since_entry` — the *danger* of a run scored depends on
  how much cushion is left, not on `runs_since_entry` alone (1 run given up
  entering with a 1-run lead is nearly fatal; the same run entering with a
  4-run lead barely matters). Biggest single improvement.
- `entry_inning:outs_since_entry` — how much of the appearance is "done"
  matters differently depending on how late in the game it started.

A single derived `margin_remaining` feature and a `base_state:runs_since_entry`
interaction were tested and **not** kept (no improvement or slightly worse).
No smooth/GAM terms: unlike QS's sharp threshold at 18 outs, save-situation
outcomes don't have an analogous single nonlinear boundary, and the
situation-gated training set (14.7k appearances) is much smaller than the
starter set, so a GAM would be more overfit-prone for less benefit — the two
interaction terms captured the real gains a GAM's flexibility would
otherwise chase. Held out by appearance (14,723 situation-gated appearances,
11,779 train / 2,944 test), same rationale as the starter models. Result:
**84.3% overall accuracy** (vs. 46.8% always predicting the plurality
class), and calibration error improved on every one of the 4 classes versus
the additive baseline, concentrated where it matters most — the near-0 and
near-1 bins hold the large majority of the probability mass.

**A hard rule-based lock the fitted model can't perfectly reproduce on its
own, found by the user gut-checking a smoke-test example.** At entry_inning
9, up 2, having already allowed 2 runs (margin fully erased), the fitted
model alone gave only ~96% `P(blown_save)` — plausible-looking, but wrong.
Checked directly: **entering in the 9th inning or later with the entry
margin already erased is blown_save in 592/592 (100%) of 3 seasons of real
cases, no exceptions** — once the tying/go-ahead run scores that late, there's
no more of the pitcher's own team's batting left to re-establish a lead for
him to protect. `margin_remaining <= 0` is *not* a lock for an earlier
reliever (entry_inning <= 8): only 85% blown_save there, with real
hold/save/no_decision outcomes mixed in, because an earlier reliever's own
team can still bat again and pad the lead while he's still pitching (a real
example: a 6th-inning reliever pitched 4 full innings past the point his
tracked margin hit 0, because his team's LATER at-bats — not tracked by
`runs_since_entry`, which only counts runs scored *against* him — restored
it). The fitted model blends both populations and can't perfectly separate
this boundary from ~14.7k appearances; `pitcher_ev.R`'s `p_reliever_outcome()`
hard-locks `P(blown_save) = 1` when `entry_inning >= 9 & (entry_margin -
runs_since_entry) <= 0`, mirroring `p_sho()`'s `er > 0` hard-zero for the
same reason — a known, verified rule-based boundary a model fit on a blended
population can't reproduce exactly for the specific slice where it's truly
deterministic.

**Output:** `data/reliever_outcome_model.rds`. `pitcher_ev.R` exposes
`is_save_situation(entry_margin, entry_base_state)` (the gate),
`p_reliever_outcome(...)` (the 4-class probabilities, with the hard lock
applied), and `expected_reliever_bonus(...)` (the point-weighted EV:
`3*P(save) + 2*P(hold) - 2*P(blown_save)`, 0 if not a situation, and
short-circuited to the realized outcome once the reliever is no longer
active — same `still_active` pattern as the starter model). Manual
spot-check CLI: `3_pitcher_ev/check_reliever_prob.R`.

**CG-bonus: done.** The compound Layer-2 outcome, not raw MLB CG — a normal
complete game only keeps the +5 bonus at `outs > 21` (the CG-penalty rule
strips it for a <=21-out "complete" game, e.g. rain-shortened or a 7-inning
doubleheader), OR the Darvish rule grants the same +5 at `outs >= 27` without
an official CG. Base rate is 0.6% (87 positives out of 14,568 starter-games)
— far too sparse for the same empirical-binning approach as QS, since most
`(outs, er, pitch_count)` cells would have 0-1 positive examples. Fit a
logistic regression on `(outs, er, pitch_count, base_state)` instead, which
borrows strength across nearby states by construction rather than needing raw
counts in each individual cell. Output: `data/cg_bonus_model.rds`.

**Shutout: done.** The +5 shutout bonus, which in `build_timeline.R` fires
either on the official MLB shutout stat (`sho > 0`) OR the Darvish-rule
shutout add-on (`outs >= 27 & cg == 0 & er == 0`, a 9+ inning pitcher not
credited an official CG who allowed 0 ER) — the label matches exactly which
appearances earned that +5. Base rate 0.36% (52 positives), comparable
sparsity to CG-bonus, so it's a logistic GLM on the same
`(outs, er, pitch_count, base_state)` features (a data-hungry GAM isn't
warranted at 52 positives). Fit as a standalone binary outcome (not
decomposed into P(CG)×P(0 runs)), consistent with how QS and CG-bonus are
each fit independently and summed in EV. Because a shutout requires 0 runs,
`pitcher_ev.R::p_sho()` **hard-zeros** the probability whenever `er > 0`
rather than trusting the GLM's `er` slope to extrapolate an exact 0 there.
Output: `data/sho_model.rds`. Calibrates well on the held-out 20% (weighted
mean |pred−realized| ≈ 0.0002; the low-probability bin, where nearly all mass
sits, is 0.00360 predicted vs 0.00361 realized). Sanity: a starter at 24 outs
/ 0 ER / 85 pitches / bases empty reads P(SHO) ≈ 0.58 (right next to P(CG) ≈
0.60 — at 8 scoreless innings a shutout is almost as likely as finishing at
all), and P(SHO) snaps to 0 the instant an earned run scores.

**Held out by appearance, not by season.** All models are validated on a
random 20% split of whole `(game_id, pitcher_id)` appearances (11,655
train / 2,913 test), not a held-out season and not a random split of
individual moment-rows. Not by season: pitching environment (league-wide
scoring, usage patterns) drifts year to year, so holding out one specific
season partly measures "did the environment shift" rather than "does the
model generalize" — and with only one season available to hold out, those
two effects can't be told apart. A random split across all three pooled
seasons instead averages over whatever year-to-year drift exists in the
training data itself. Not by moment: every row from one appearance shares
the same eventual outcome, so a moment-level random split would leak the
answer between train and test (adjacent moments from the same start landing
on both sides) — splitting whole appearances keeps train/test genuinely
independent.

**Validation gate — calibration (done, strong):** on the held-out 20% of
appearances, binning predicted `P(QS)` into deciles and comparing to the
realized QS rate in each bin tracks within ~1-2 percentage points across the
entire 0-1 range (e.g. predicted 0.549 vs realized 0.535 in the 0.5-0.6
decile; predicted 0.976 vs realized 0.975 in the 0.9-1.0 decile). CG-bonus
calibration (checked in quintiles, given the low base rate) also tracks well
in relative terms: predicted probability rises through the quintiles
(0.0001 -> 0.0008 -> 0.002 -> 0.005 -> 0.030) and realized rate rises with
it (0 -> 0 -> 0.0007 -> 0.005 -> 0.033).

**Validation gate — convergence (design note, not a grid property):** the
grid does **not**, and should **not**, show `P(QS)` near 0/1 at every
appearance's last observed moment while the pitcher is still active — this
was checked directly and initially looked like a failure (mean `P(QS)` at
the final observed state for eventual non-QS starters was 0.244, not near
0) until the cause was traced: the most common state non-QS starters are
pulled at is `outs=15, er=0-4` — a genuinely ambiguous state (many starters
at that exact state DO go on to finish a QS), so `P(QS) ~ 0.3-0.5` there is
*correct* uncertainty, not miscalibration. "EV collapses to realized points
once the pitcher is removed" is a property `expected_pitcher_points()` in
`pitcher_ev.R` implements directly via its `still_active` argument (querying
whether this pitcher is still the active pitcher as of the latest game
moment) — not something `(outs, er, pitch_count)` can encode on its own,
since that state has no "still pitching" flag. Once `still_active = FALSE`,
the function short-circuits straight to `5 * (final_qs + final_cg_bonus +
final_sho)` (the realized outcome), skipping the models entirely.

**Known simplification — `P(QS)` reads exactly 1.00 at deep-locked states**
(e.g. 24 outs / 0 ER): empirically 0 of 171 historical starter-moments there
ever ended non-QS, so the model learned 1.0. Strictly it should be ~99% — a
pitcher still on the mound *could* give up 4+ ER before removal (or via
inherited runners after) — this is a zero-cell, not a true zero. Left as-is:
the EV error is ~0.05 points (a 5-pt bonus × ~1% miss) at a state where the
start is essentially over, and it never moves a WP swing. Not worth a
probability clamp or additive-smoothing refit; flagged here so the 1.00 isn't
mistaken for an unnoticed bug or a real claim of certainty.

Output: `3_pitcher_ev/pitcher_ev.R` defines `expected_pitcher_points()`,
used by Stage 4. It also exposes `p_qs(outs, er, pitch_count, base_state)`,
`p_cg_bonus(...)`, and `p_sho(...)` directly for inspection.

**Manual spot-check CLI: `3_pitcher_ev/check_qs_prob.R`.** Punch in a live
pitcher state and see P(QS), P(CG-bonus), P(shutout), the bonus EV, and how
many historical starter-moments sat at that exact `(outs, er, base_state)`:
```
Rscript real_time_probability/3_pitcher_ev/check_qs_prob.R <outs> <er> <pitch_count> <base_state> [realized_points]
```
`base_state` is one of `empty 1 2 3 1_2 1_3 2_3 1_2_3` (which bases are
occupied). `realized_points` is optional — pass it to also see the total
expected points (realized + bonus EV). Remember `outs` = innings × 3.
Examples:
```
# 6 IP, 3 ER, 100 pitches, bases loaded -- P(QS) = 28.1%
Rscript real_time_probability/3_pitcher_ev/check_qs_prob.R 18 3 100 1_2_3
# same line but bases empty -- P(QS) = 80.2% (the base_state distinction)
Rscript real_time_probability/3_pitcher_ev/check_qs_prob.R 18 3 100 empty
# 8 IP, 0 ER, 85 pitches -- P(SHO) ~58%, big stacked bonus EV
Rscript real_time_probability/3_pitcher_ev/check_qs_prob.R 24 0 85 empty 25
```

**Training data (done): 2023-2025 scraped, full MLB-wide regular seasons.**
This model is a property of MLB pitching in general (how a start/appearance
at a given state tends to finish), not of this specific league's rosters or
scoring rules, so it does **not** need multiple fantasy seasons of history —
just enough scraped MLB play-by-play to fill the state grids with reasonable
counts per cell. `run_full_scrape_historical.R` (new driver, same pattern as
`run_full_scrape_2026.R`) pulled every 2023/2024/2025 regular-season game,
using each year's actual `regularSeasonStartDate`/`regularSeasonEndDate` from
`statsapi.mlb.com/api/v1/seasons` rather than assumed dates (2024 starts
unusually early, 2024-03-20, the Seoul Series opener) — full MLB-wide
coverage each year, not scoped to this fantasy league's calendar or rosters,
confirming the earlier finding that `scrape_pbp_game()`/`pbp_game_ids()`
needed no scraper changes, just a new driver script and 3 more `scrape_pbp()`
calls. Result: **7285/7285 games processed, 0 failed**, reconciliation rate
consistent with 2026's (~0.04% of stat-cells patched each year: 161/2023,
164/2024, 206/2025), ~20.6-20.9k pitcher-game lines and ~4850-4860 MLB starts
per season. `build_entry_context.R` (see above) was generalized to loop over
a season list (now `2023, 2024, 2025, 2026`) instead of a single hardcoded
year, producing **55,763 reliever entry-context rows** total
(15766/15817/16002/8178 by season) — same near-zero miss rate as 2026 (1
ungrounded appearance per season, always an isolated single-game edge case),
same entry_outs distribution (~74% clean 0-out entries every year), and the
same save-situation clustering pattern (~85% in the expected 9th-inning/
margin-1-3 quadrant, remainder explained by MLB's "tying run on base/at bat/
on-deck" save rule) validated independently per season. `pitcher_ev.R` will
be the first script that needs to read **across** several seasons'
`pbp_pitchers_<season>.csv`/`pitcher_entry_context_<season>.csv` files at
once (`map_dfr` over the season list) — every prior script so far has only
ever read one season.

**Cross-season checks specific to older MLB rules (done):** the automatic
extra-innings runner (in effect through 2023, since removed) is correctly
captured — a 2023 game entering the 10th shows the ghost runner already on
`on_2b` at the very first moment of the inning (before any at-bat happens),
and when he scores, the responsible pitcher gets `run_allowed` but correctly
**not** `er` (matching the box score's own earned/unearned split, 0
reconciliation mismatches on that game) — confirming the earned/unearned
distinction holds on the one historical-season-specific state-affecting rule
that 2026 doesn't exercise. Pitch count was also cross-checked against a
2024 game's official box score across all 4 of that game's pitchers (Kevin
Gausman, Michael Lorenzen, José Ureña, Dane Dunning) — exact match on every
one, on top of the earlier 2023/2026 spot checks, so `pitch_count` is now
verified against `numberOfPitches` in every scraped season. The two
"structural" reconciliation games flagged during the historical scrape
(2023's `717497`, 2025's `778293`) were inspected directly and match the
same isolated-attribution-edge-case pattern as 2026's two structural games
(a strikeout or walk/wild-pitch pair misattributed between two players in
one play) — not a new failure mode, and already caught/patched by the
existing reconcile-and-patch mechanism.

## Stage 4 — Win-probability engine (engine done, validation not started)
`win_prob.R`. This is an **independent analysis** from the old day-level model
(`models/`, `data/win_prob/`) — no reconciliation with it. All production/points come
from the minute-by-minute pbp/timeline reconstruction, never from `daily_stats`' own
point totals; `daily_stats` is used only for roster membership (same as Stage 2).
Full design doc: `C:\Users\Zach\.claude\plans\quirky-sleeping-bunny.md` (the approved
plan this section is being built from). Consistent in spirit with the existing
season/playoff simulators in `helpers.R` (`sim_season`, truncated-normal playoff sims),
which serve as an optional cross-check, not a modeling anchor.

**Current status (as of 2026-07-02):**
- **Done — historical timelines back-filled.** `2_score_timeline/build_timeline.R` is
  now parameterized by season (was hardcoded to 2026) and run for 2023-2026, each
  writing `timeline_<season>.csv`. The season's opening day (needed to map ESPN scoring
  periods to calendar dates) is derived from `min(pbp game_date)` rather than hardcoded
  — confirmed correct even for the international-series openers (2024 Seoul 3/20, 2025
  Tokyo 3/18), since PBP was scraped from each year's actual `regularSeasonStartDate`.
  Validation is **deliberately loose** for the back-fill (not gated on an exact ESPN
  match like Stage 2's 156/156): the win/loss label for every calibration matchup comes
  from **our own reconstructed totals**, not ESPN's, so a residual point-or-two parser
  gap doesn't matter. After wiring in the season-specific boundary-day start-cap penalty
  ledgers (`data/red_flags/penalties_<season>.csv`, user-supplied for 2023-2025; the
  un-suffixed `penalties.csv` is 2026's — these are keyed by team NAME + matchup_id,
  neither season-unique, so mixing them across seasons would leak one season's penalty
  onto another's same matchup_id): 267/276, 269/276, 267/276, 156/156 team-matchups
  exact for 2023/2024/2025/2026 respectively, mean abs gap 0.09-0.18. `rp_penalties.csv`
  (RP-appearance-cap overages) remains unapplied for all seasons — a small, pre-existing
  gap (a few points/team-matchup), deliberately left for later.
- **Done — empirical production distributions** (`4_win_prob/build_production_
  distributions.R` → `data/prod_dist_batting.csv`, `prod_dist_batting_slots.csv`,
  `prod_dist_pitching.csv`). Built from full-season pbp (every MLB PA/appearance
  2023-2026), NOT from `timeline_<season>.csv` (which only covers PAs by players
  fantasy-rostered during that specific matchup week — too small a sample, and biased
  toward whoever was hot that particular week).
  - **Batting order slot is derived, not stored**: `pbp_moments` has no MLB
    batting-order field (`lineup_id` elsewhere in this project is ESPN's unrelated
    fantasy ROSTER slot). Since the away team always bats in `top` and home in `bottom`
    for the whole game, `(game_id, half)` is a stable team-at-bat sequence across all 9
    innings; `slot = ((PA rank within that sequence - 1) %% 9) + 1`. Purely positional
    (not tied to one human batter), so pinch hitters inherit the slot automatically.
  - **Per-PA point attribution**: a batter's own stat events (hit type, BB, K, HBP, RBI,
    SF, GIDP, CS, error) attribute cleanly to his own at-bat moment. `run` (run scored)
    is the one exception — a runner already on base can score on a LATER batter's hit,
    so that event's moment belongs to someone else. Known, deliberate simplification:
    a player's run-scored points for a game are spread evenly across his own PAs that
    game (preserves the correct total/mean, slightly understates within-game PA-to-PA
    variance — acceptable since Stage 4 sums many PAs).
  - **Roster-population filter — found to matter a lot for pitching, confirmed by the
    user's own instinct.** The full MLB player pool is the wrong population: a 12-team
    league's rosterable pool is talent-selected, so the average ROSTERED start is
    better than the average of all ~750 MLB pitchers' starts. Filtered to any
    `(player, game-date)` where `daily_stats_<season>.csv` shows that player
    `in_lineup` for SOME team that day, across the whole league/season (population
    membership only — scoring still comes from pbp, never `daily_stats` totals).
    Confirmed directly: restricting to the rostered pool raises mean base points per
    start by ~20% (9.48 → 11.4) and per relief appearance by ~12% (2.17 → 2.42), while
    batting's per-PA slot means shift only modestly (+0.02 to +0.04/slot) — pitching is
    far more talent-selected by fantasy rostering than batting, exactly as predicted.
  - Per-player **shrinkage** toward the slot mean, weight `n_PA/(n_PA + 50)` (~2 weeks
    of a starter's PAs) — verified directly on thin-sample players (a 2-PA player's raw
    mean of -0.25 shrinks to 0.46, close to his slot's 0.485 prior; a 685-PA player's
    0.445 barely moves).
- **Done — remaining-opportunity models** (`4_win_prob/build_remaining_opportunity.R`
  → `data/remaining_pa_table.csv`, `data/rest_of_start_table.csv`,
  `data/team_schedule.csv`, `data/batter_team_by_game.csv`; roster-population logic
  shared with Component 2 via `4_win_prob/roster_population.R`). Three pieces:
  - **Remaining-PA table** (in-progress batter reactivity — the core "inning 8 vs
    inning 1" ask): keyed on `(inning_bucket, half, outs_before, target_slot)`, no
    roster filter (batting-order mechanics are a scheduling fact, not talent-selected).
    Batting-order slot is DERIVED, not stored anywhere in the pbp data — the away team
    always bats in `top` and home in `bottom` for the whole game, so `(game_id, half)`
    is one continuous 9+-inning batting sequence;
    `slot = ((PA rank in that sequence - 1) %% 9) + 1`. For every historical PA, computed
    the remaining count for ALL 9 target slots (not just whoever's actually up at that
    row) via a vectorized reverse-cumulative-sum per `(game_id, half)` group. Extra
    innings (10+) collapsed into one bucket (sparse past inning 9; mechanically similar
    to each other). **Real bug found and fixed via a user sanity-check**: the
    cross-season combination step wrote
    `summarise('n' = sum(n), 'x' = sum(mean_remaining * n) / sum(n))` — inside a single
    `summarise()` call, dplyr evaluates expressions sequentially, so the first
    expression's new scalar `n` (season total) SHADOWED the original per-season `n`
    vector for the second expression, silently collapsing the weighted average into an
    unweighted `sum(mean_remaining)` across seasons (~4x too high with 4 similar-sized
    seasons — a leadoff hitter at the literal start of a game showed 16.9 expected
    remaining PAs instead of the correct ~4.2). Fixed by using distinct output names
    inside `summarise()`, deriving final columns in a separate `mutate()` after. Final,
    correct result: 4.22 remaining PAs for a leadoff hitter at inning 1/0 outs,
    decreasing smoothly to 0.74 by inning 8 and ~0.5 by innings 9-10+.
  - **Rest-of-start sampler** (in-progress pitcher reactivity): expected remaining BASE
    points (outs/hits/ER/BB/HBP/K/WP/balk/pickoff — everything except the QS/CG/SHO
    bonuses Stage 3 already models) conditioned on `outs_bucket` (whole innings
    completed), using the SAME roster-population filter as Component 2 (`roster_pop$
    starts`). Coarser than the plan's original 3-way `(outs, pitch_count, base_state)`
    grid — outs and pitch_count are highly correlated and a 3-way grid gets sparse fast
    once split by season; a known, deliberate simplification. Result: 12.6 remaining
    base points at outs=0, decreasing monotonically to ~0 by outs=27 (9 IP) — broadly
    consistent with Component 2's 11.4-point full-start mean (some gap expected between
    two independently-aggregated totals, events-stream-based here vs box-score-based
    there).
  - **Future-games-per-team lookup**: `team_schedule` (every `(season, team, game_date,
    game_id)` a team played, derived directly from `pbp_pitchers` — every game has
    exactly 2 participating teams, so no separate schedule source is needed;
    doubleheaders correctly counted as 2 games via distinct `game_id`) and
    `batter_team_by_game` (pbp has no batter-team field, only `pitcher_id` — a batter's
    team for a given at-bat = the game's OTHER team relative to his opposing pitcher's
    known team). Verified: 161-162 games/team in a full season (correct MLB length).
    Pooled across seasons, team codes show 31 distinct values, not 30 — not a bug (each
    individual season correctly has exactly 30): the Athletics rebranded from `OAK`
    (2023-2024) to `ATH` (2025-2026, the Sacramento relocation); `team_schedule` is
    always used scoped to one season, so this never collides two teams' schedules.
  - **Remaining RP appearances** (`data/rp_appearance_rate.csv`) — an empirical
    per-reliever appearance RATE, not a fill-to-cap model like SP (there IS a
    documented RP-appearance cap in `scoring_rules.csv`, "> 5 per matchup," but
    `data/red_flags/rp_penalties.csv`'s semantics are ambiguous on inspection —
    `n_rp=4` rows still carry a penalty despite being under the stated cap — and
    applying that mechanism is explicitly deferred, same as the earlier decision to
    leave it unwired in `build_timeline.R`). For each rostered reliever: fraction of
    his rostered-as-pitcher days he actually appeared in relief, with shrinkage
    (`n/(n+20)`) toward the league-wide rate for thin samples.
    **Real bug found via a user gut-check** ("1 in 10 games seems very sparse for
    the average RP"): the population used for the rate's denominator
    (`roster_pop$relief`) is deliberately broad in Component 2 (any pitcher
    lineup slot, fine there since it only gates which REAL appearances count) but
    using that same broad population as a rate DENOMINATOR here silently mixed in
    SP-slot rostered days (lineup_id==14, ~66% of that population), which have a
    near-0 relief-appearance rate by definition (a manager isn't expecting relief
    production from his SP slot) — dragging the league-wide average down to a
    misleadingly sparse 0.118. Confirmed directly (2025): lineup_id==14 days have
    rate 0.0015 vs lineup_id==15 (the true RP slot) at 0.347. Fixed by adding a
    narrower `roster_pop$relief_slot` population (lineup_id==15 only) in
    `roster_population.R`, used ONLY by this rate model — Component 2's existing
    `relief` population and validated numbers are untouched. Corrected league-wide
    rate: **0.349** (roughly one appearance every 3 days). Verified against a real
    player: the top appearance-rate reliever (614 rostered RP-slot days, 210 real
    appearances, rate 0.342) is Raisel Iglesias, a real MLB closer — not noise.
- **Done — start-cap handling** (`4_win_prob/start_cap.R`): two deterministic pieces,
  kept separate so the SP block never becomes a distributional coupling across a team's
  pitchers (which would break the analytic CLT win-probability path). `projected_
  remaining_starts(cap, starts_used_so_far)` fills to exactly the matchup's `start_cap`
  and never projects a crossing — future starts stay independent full-start draws.
  `crossing_fraction(cap, starts_before_today, starts_begun_today)` is the reactive,
  play-by-play piece: the instant an over-cap start begins, that day's starts each
  count at `(cap - starts_before_today) / starts_begun_today` — retroactively scaling
  down the already-counted starts on that day, self-correcting live as further starts
  begin. **Verified against a real boundary day**: Blasphemous Hot Takes, matchup 11
  (2026), scoring_period 82 — cap 8, 5 starts used through the prior day, 4 more begin
  that day (Logan Webb 28.5, Bryce Elder -9, Kyle Harrison 22.5, Spencer Arrighetti 8.5,
  raw total 50.5). `crossing_fraction(8, 5, 4) = 0.75`; scaled total 37.875; implied
  penalty 12.625 — essentially exact against the manually-curated
  `data/red_flags/penalties.csv` ledger's 12.5 (tiny residual likely the league's own
  half-point rounding).
- **Done — Stage 3 EV integration** (`4_win_prob/pitcher_projection.R`). Stage 3's
  `pitcher_ev.R` gives a MEAN bonus EV; the CLT engine needs a VARIANCE too (a team's
  remaining production is `Normal(Σmeans, Σvariances)` across independent player
  contributions). This file adds the variance layer for two contexts: (A) **live
  state** (`starter_bonus_mean_var()`, `reliever_bonus_mean_var()`) — remaining bonus
  EV mean+var from a pitcher's CURRENT state, to sum with Component 3b's rest-of-start
  base mean+var; (B) **projected future appearance**
  (`future_start_bonus_mean_var()`, `future_relief_bonus_mean_var()`) — mean+var for a
  FULL not-yet-started appearance, to sum with Component 2's full-appearance base
  distribution. Starter variance is an approximation (QS/CG/SHO treated as independent
  Bernoulli(p, value), `var = p(1-p)value²`, summed — not exactly independent, but
  consistent with the engine's broader independent-contributions design). Reliever
  variance is EXACT — `p_reliever_outcome()` already returns the full 4-outcome
  probability vector, so `Var = E[bonus²] - E[bonus]²` needs no independence
  assumption.
  - **A future start** uses Stage 3's models evaluated at the literal expected entry
    state (0 outs/0 ER/0 pitches/empty bases) — exact, not approximate, since every
    real start begins identically (unlike relief, there's no distribution of possible
    entry states to average over).
  - **A future relief appearance has no single "expected entry state"** — an
    appearance might not even be a save situation at all, and if it is, the entry
    context varies enormously. Uses the empirical, already-validated appearance-level
    outcome rates from Stage 3's own training data instead (the realized historical
    average, no model extrapolation). **Found the SAME roster-selection bias again,
    at a much larger magnitude than anywhere else in Stage 4**: Stage 3's
    `reliever_state_stream_2023_2025.csv` was built from the FULL MLB reliever pool,
    not roster-filtered. Confirmed directly: a rostered reliever's save rate is
    31.2% (relief-slot-only population) vs 7.7% for the full MLB pool — a >4x
    difference — and "never even a save situation" drops from 69.1% to 45.0%. Using
    the unfiltered rate would have understated a generic future relief appearance's
    bonus EV by more than half (0.47 vs the corrected 1.07). Recomputed using the same
    `relief_slot` (lineup_id==15) population from Component 3.
  - **Validated via cross-check against Stage 3's own documented example**: the
    live-state reliever smoke test (entering the 9th up 2, bases empty, fresh) gives
    mean bonus EV = 2.538, matching Stage 3's own previously-documented value of 2.54
    for the identical scenario almost exactly — confirms the new variance wrapper
    correctly reuses the existing mean logic rather than diverging from it. The fresh
    future-start bonus mean (1.88) is also internally consistent with Stage 3's
    documented ~35% overall QS rate (5 × ~0.37 ≈ 1.88).
- **Done — the WP engine itself** (`4_win_prob/win_prob.R` → `data/win_prob_<season>.csv`).
  Walks a matchup pairing's timeline in `end_time` order and, at every scoring play,
  recomputes both teams' win probability from the CLT formula:
  ```
  wp(t) = Φ((realized_A + μ_A - realized_B - μ_B) / sqrt(σ²_A + σ²_B))
  ```
  where `μ`/`σ²` are each team's remaining-production mean/variance, summed across every
  rostered player's independent contribution — this file only ASSEMBLES the pieces built
  above (Components 2-4), it fits no new model. This section documents what actually
  shipped; see the plan file (`C:\Users\Zach\.claude\plans\quirky-sleeping-bunny.md`) for
  the original design if useful, though several details below diverge from it based on
  what a real-matchup gut-check surfaced.

  **`matchup_id` is a scoring WEEK, not a unique pairing.** `df_start`/`schedule_<season>.csv`
  share one `matchup_id` across all 12 teams/6 concurrent head-to-head games that week —
  confirmed directly (`schedule_2025.csv`'s `matchup_id==1` has 6 rows, 12 distinct
  `team_id`s). The real pairing is one row of `schedule_<season>.csv`, keyed by
  `(matchup_id, game_id)` — `game_id` there is the fantasy schedule's own per-pairing row
  id, unrelated to MLB's pbp `game_id` despite the shared column name. `win_prob.R` takes
  both and iterates every real pairing per season via `map2_dfr`.

  **Live state is reconstructed from `pbp_moments`, not stored on the timeline.** The
  timeline is a pure scoring-event stream (no outs/inning/pitch_count/base runners), so a
  player's live state as of any event's `end_time` is the most recent `pbp_moments` row in
  his game at or before that timestamp — built once per season as a per-game state stream
  (batters: `remaining_pa_table`'s exact key; pitchers: `outs_so_far`/`er_so_far`/
  `pitch_count`/`base_state`), not a per-event lookup.

  **Every rostered player is in exactly one of three states at any instant**, checked via
  `game_id`-keyed real timestamps (see the bug list below for why this took several
  iterations to get right): (1) mid-game right now — live-state production; (2) has
  future games later in the matchup week — full expected-game production, gated purely on
  each game's own real end timestamp; (3) both at once (live today AND has later games
  this week) — both pieces sum, they are NOT mutually exclusive.

  **Start-cap interaction**: the SP fill-to-cap budget (`cap - starts_used`) is a
  TEAM-WIDE shared pool, not per-pitcher — see the bug list for why an earlier version
  massively over-counted by applying it independently to every rostered SP.

  **Terminal event**: since the timeline only has rows on scoring plays, the very last
  real event of a finished matchup still looks "mid-game" to the engine (the last batter
  who made an out could, as far as the model knows, still bat again). A synthetic
  `matchup_end` row is appended once a pairing's actual last day (`df_start`'s
  `end_period`, not the timeline's own last event date — those can differ if the final
  day has no qualifying scoring play) is reached, forcing both teams' remaining μ/σ² to 0
  — giving an exact 0/1 terminal WP by construction.

  **Real bugs found and fixed via a live gut-check on a real matchup**, not caught by any
  automated test — the plan's calibration/CLT-vs-MC checks (Component 6, not yet built)
  would likely have caught some of these eventually, but a human staring at one real
  matchup's WP curve and asking "does this make sense" caught them faster:
  1. **`split()` data/grouping-vector misalignment.** `batter_state_by_player_day`/
     `pitcher_state_by_player_day` were built as `split(x %>% arrange(end_time), with(x,
     paste(...)))` — `split()` matches its two arguments by POSITION, but the first arg
     was the re-sorted frame while the second (the grouping key) was derived from the
     ORIGINAL unsorted frame. Every row silently landed in the wrong (player, game_date)
     bucket — a live-state lookup could return PAs from an unrelated game months earlier.
     Caught via "16% WP right before a nearly-decided game makes no sense."
  2. **Calendar-date-STRING day-boundary cliff.** `remaining_future_games()` originally
     compared `game_date` strings (`future_date > as_of_date`). Since `as_of_date` came
     from whichever event the engine happened to be processing, one team's next play
     could advance the shared date by a full calendar day while the OTHER team's
     late-evening game (timestamped past midnight UTC) hadn't actually finished —
     yanking out a whole day's future-production credit for every rostered player at
     once. Fixed by keying "has this game truly ended" off each game's own real
     timestamp, not a date-string comparison.
  3. **`(team, game_date)`-collapsed game windows broke on a suspended game.** A team's
     game window (start/end timestamp, home/away) was originally
     `group_by(team, game_date) %>% summarise(min/max)` — wrong whenever a team's games
     don't map 1:1 to calendar dates. Confirmed directly: a real suspended-and-resumed
     game (Braves, 2026-06-16 suspended, completed 2026-06-17) has pbp rows spanning two
     `game_date` labels for one `game_id`, causing the engine to flip between
     "active"/"not active" as events from the two labels interleaved — a spurious ~80pt
     single-step swing that reversed a few seconds later. Fixed by keying every game
     window strictly by `game_id` (`game_window`, built once per season), so a suspended
     game or a real doubleheader both resolve unambiguously.
  4. **Sub-second timestamp precision mismatch.** `pbp_moments$end_time` carries
     sub-second precision; `timeline_<season>.csv` (every `as_of_time` the engine ever
     compares against) is truncated to whole seconds on its own CSV round-trip. A game's
     real first moment (e.g. `17:36:50.71`) could be LATER than a timeline event at the
     same displayed second (`17:36:50.00`), so `game_start_time <= as_of_time` was
     spuriously FALSE for exactly one event — the player was treated as not-yet-active
     one event too long. Fixed by flooring game-start / ceiling game-end timestamps to
     whole seconds (erring toward calling a game active early / ended late, the safe
     direction).
  5. **SP start-cap budget applied per-pitcher instead of team-wide (the largest bug).**
     `proj_starts <- min(n_future, cap - used)` was computed fresh for EACH rostered SP
     independently and summed — so a team with 9 rostered SPs and a 5-start remaining
     budget could credit up to 5 projected starts to EVERY one of those 9 pitchers (45
     total) instead of splitting one 5-start budget across the roster. Caught by building
     a user-requested per-event audit table (`4_win_prob/audit_matchup.R` — not part of
     the production pipeline, a standalone diagnostic) showing `n_sp_remaining` as high
     as 33-37 for a single 7-day/8-cap matchup, and `projected_ending_score` routinely
     exceeding 700 for a team whose real full-week total was 363. Fixed by tracking ONE
     shared `budget_left` that decrements as each SP's projected starts are assigned.
     This single fix took the audit table's single-step `projected_ending_score` jumps
     from 74 (many >100pts) down to 1 (15pts).
  6. **Live-today and future-later-this-week treated as mutually exclusive (SP and RP).**
     Even after fix #5, a pitcher live in today's game had his ENTIRE remaining-week
     future credit silently dropped (an `if (live) ... else (future) ...` structure),
     rather than both pieces summing. Caught via a precise trace: a reliever's live EV
     while blowing a save (correctly negative, -1.28) was being treated as his WHOLE
     week's projection, when it should have been `live_EV + rest_of_week` — the CHANGE
     when his appearance ended and locked into realized should have been small (his live
     EV disappearing, replaced by nothing, since rest-of-week was already separately
     counted), not the full ~8pt swing of adding his entire future estimate back from
     scratch. Fixed by running both pieces unconditionally for RP (live-state credit for
     today if active, PLUS future-games credit for every other remaining game, with the
     currently-active game explicitly excluded from the future count so it's never
     double-counted). **SP kept the team-wide shared-budget model** (individual SP
     futures were never independently tracked in the first place, by design — 3a's
     fill-to-cap is inherently a team aggregate, not per-pitcher), but still gates the
     shared future-starts pool correctly around a currently-active start.
  7. **Start-cap crossing keyed on calendar day instead of each start's real begin
     timestamp.** `starts_used` was computed as "all of today's starts count from the
     first event of today," even though a specific start might not begin for several more
     hours in real time — retroactively removing a future-start credit hours before that
     game had actually begun, with no offsetting live-state credit yet (since the game
     genuinely hadn't started). Fixed by tracking each real start's own begin timestamp
     (`starts_used_as_of()`, binary-search style count of "starts whose real begin
     timestamp is `<= as_of_time`"), so the cap only ever crosses at the exact moment a
     start truly begins — by which point fix #5/#6's opening-state smoothing has already
     swapped that pitcher from future-start to live-state credit, so no net loss occurs.

  **Net effect of fixes 1-7**, verified on the canonical Zach-vs-Luke matchup (2026,
  matchup_id 12, game_id 69 — the same pairing Stage 2 validated exactly against ESPN):
  the audit table's single-step `projected_ending_score` jumps went from 74 flagged
  (worst -148.8pts) down to 0 flagged above 10pts (worst -9.1pts), and `projected_ending_
  score` itself now stays consistently in a realistic 279-380 range for the whole matchup
  (previously spiking past 700+ at times) — matching the team's real final score of 363.
  WP correctly resolves to exactly 100% for Zach (the true winner, 363-361) via the
  synthetic terminal event.

  **Diagnostic tooling built alongside** (not part of the production pipeline):
  - `4_win_prob/audit_matchup.R` — the per-event, per-team breakdown table that found
    bugs 5-7: `end_time, event, team_id, realized_score, n_pa_remaining, n_sp_remaining,
    n_rp_remaining, pa_points, sp_points, rp_points, mu_remaining, projected_ending_score`,
    plus an automatic single-step->10pt jump flagger. Re-implements `win_prob.R`'s exact
    logic (kept in sync by hand, not sourced — the two have diverged during debugging
    more than once) rather than re-deriving it, specifically so its numbers can be
    trusted as "what the engine actually computed," not an approximation.
  - `4_win_prob/check_matchup12.R` — one-pairing driver (sources `win_prob.R`'s setup,
    calls `build_matchup_wp(12, 69)` directly) for fast iteration without a full-season
    run; also renders a static ggplot PNG (`data/win_prob_matchup12_check.png`).
  - `viz/viz_timeline.R` — extended (was Stage 2-only) to add a second panel below the
    existing score-over-time chart, sharing the same de-dead-timed x-axis: win
    probability over the whole matchup, built live from `build_matchup_wp()`. Takes
    `<matchup_id> [fantasy_game_id] [season]`; writes `data/timeline_matchup{id}_viz.html`.

  **Not yet applied**: the REALIZED-side start-cap crossing adjustment (rescaling an
  over-cap day's already-COUNTED points via `start_cap.R`'s `crossing_fraction()`) is not
  wired into `win_prob.R` yet — the timeline's `running_team_total` isn't split out by
  stat/player at the granularity needed to isolate "today's SP points" from a team's
  running total. The projection-side fill-to-cap gating (which IS applied) already
  prevents the engine from ever projecting an over-cap start as NEW production, so this
  is a smaller residual gap than it sounds; tracked as a follow-up refinement.

- **Not started:** validation (Component 6 — calibration, CLT-vs-Monte-Carlo agreement,
  WP->0/1 at matchup end as a training-time check across many historical matchups rather
  than the one-off gut-check above, and a `check_win_prob.R` CLI spot-checker). See the
  plan file for the full design.

**Validation gates (planned, not yet built):** WP must converge to 0/1 at matchup end
across many historical matchups (not just the one gut-checked above), and be
**calibrated** — binned predicted WP should match realized win rate. Calibration should
be checked **separately for standard 7-day weeks vs the longer all-star/playoff weeks**,
not just pooled — the longer weeks are a much smaller sample (3-4/season) and are exactly
the highest-stakes case, so a silent calibration gap there is the worst place to have one.

**Training data:** unlike Stage 3, this stage genuinely depends on this
specific league's history — roster construction, lineup-slot conventions, and
league rules (start cap, week length) that have changed release to release
(`data/df_start.csv` shows the regular-season start cap moving between 5, 8,
11, and 13 across 2016-2026, plus different playoff-week caps/durations).
Pooling too far back risks training the remaining-production and calibration
models on rules that no longer apply. **2022-2026 (5 fantasy seasons,
`daily_stats_<season>.csv` available for all of them) share a consistent
regular-season start_cap of 8**, so that's the training window for this stage
— old enough for a real sample of matchup outcomes to calibrate against
(~22 matchups/season x 6 games = well over 500 team-matchups across the
window), recent enough that the rule confound stays small. `season`/`start_cap`
should still be carried as an explicit feature rather than assumed constant,
since matchup 1/14-16/playoff weeks vary even within this window.

**Exclude non-contending teams from playoff-week training rows.** The
schedule shows all 12 teams still playing games during the two playoff
matchups (e.g. 2025 matchup_id 22-23) — this league runs a real top-4
bracket alongside a full-league consolation bracket in parallel, so most
"playoff week" games are actually consolation games between teams with
nothing left to play for. Those rosters are frequently on autopilot (no
active streaming/lineup management) and would teach the remaining-production
model that playoff-week play patterns differ from real ones, when it's really
just an incentive artifact. The exact top-4 cutoff already exists in
`helpers.R`'s `get_playoffs(wins, points)` / `get_playoff_seed(wins, points)`
— reuse it directly rather than reimplementing: for each season, compute
cumulative `wins`/`points` through `reg_season <- max(df_start$matchup_id[!df_start$playoffs])`
(the last non-playoff matchup), take the top 4 by `(wins, points)` (ties
broken by points, same as `update_data.R`'s own playoff-odds pipeline), and
restrict playoff-week (`playoffs == TRUE`) training rows to just those 4
teams' games per season. Regular-season weeks are unaffected — every team is
still actively managing then.

## After Stage 4
Shiny UI (WP curve + biggest-swing plays per matchup) in the main app
(`server.R`/`ui.R`), deferred until the CSV outputs above are validated.
