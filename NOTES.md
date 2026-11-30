# Project notes

A running log of what's been built, why, and what's left. Last updated 2026-11-30.

## Where things stand
Live app: https://noname1101.shinyapps.io/tmt_fantasy_football/ (shinyapps.io account `noname1101`).
A GitHub Actions job (`.github/workflows/refresh.yml`) rebuilds the data and redeploys every day at 08:23 UTC (about 4:23am ET), September through January. It needs the repo secrets `NAME`, `TOKEN` and `SECRET`.

League: ESPN league 1938674641 (public), 10 teams, one division, H2H PPR. 14-week regular season, 4-team playoff in weeks 15-16 (seeded by record, then points for). Team ids have gaps (1-5, 7-9, 11, 12), so never assume `1:10`.

## What was built (fork of lbenz730/fantasy_baseball, ported to football)
1. **Strip and parameterize.** Baseball-only code was deleted (still in git history, starting at the initial commit `f75ffbc`). The chat bot and Luke's in-matchup win probability models are parked in `archive/`. League constants live in `config.R`.
2. **Data build** (`update_data.R`, `data/scrape_espn.R`). Scrapes teams, schedule, player-weeks, team points by position, expected standings, optimal lineups and all-star teams into `data/stats/<season>/`.
3. **Simulations** (`data/simulate.R`). 10,000 simulated seasons: playoff, last place and title odds, leverage and win totals. Outputs are in `data/playoff_odds/`.
4. **Shiny app** (`app/`). Four tabs: Stats, Season Simulations, Weekly Summary, MVPs. Every table and plot is a function in `app/tables.R`, so the same code feeds the app and the PNG exporter (`figures/weekly_summary.R`).
5. **Live win probability.** ESPN's live win probability for the week in progress is saved each run, shown on the scoreboard, and used to simulate games in progress. Live odds snapshots are saved so the odds-over-time chart can show movement within a week.
6. **Deploy and automation.** The app is deployed to shinyapps.io. `deploy.R` works in CI and locally.
7. **Luke-style visuals.** Combined advanced stats table, schedule-luck record matrix, three-team All-Stars, leverage dumbbell chart, per-team odds-over-time panels and win distribution ridges.

## How the model works
- Each team's weekly score is a normal draw. The mean blends a shrunk season average (shrunk toward the league mean by 4 games' worth) with ESPN's projection for the team's current starters.
- The weight on the projection ramps linearly from 1.0 before any games to 0.2 after 10 weeks played (0.6 after 5), then stays at 0.2. See `config$sim`.
- The weekly SD is pooled across the league and anchored to a prior early in the season. Each simulation also draws team strengths, so early-season odds stay appropriately wide.
- For the week in progress, winners are drawn from ESPN's live win probability and scores from ESPN's projected finals. Historical odds never use live data.
- Seeding: wins, then points for. Last place: fewest wins, then fewest points.

## Decisions worth remembering
- **FLEX is not a position.** FLEX points count toward the player's own position (RB/WR/TE) in all points sections and All-Stars. Lineup Efficiency still uses real FLEX rules, since "best possible lineup" follows the roster rules.
- **All-Stars** are ranked within position by total points (started or not), 1st/2nd/3rd team. Luke ranks by a 67/33 blend of z-scores of total points and PPG; we don't (see to-dos).
- **Logos.** ESPN custom-uploaded team logos return 401 without a login, so those teams use `config$fallback_logo`. Give any team an image URL in `config$logo_overrides` (named by team id).
- **Leverage chart** hides teams whose matchup is nearly decided (fewer than 50 simulated wins or losses), as Luke did, so it can be sparse late in a week.
- **Odds-over-time chart** places live snapshots between completed weeks according to how far through the week the games were.
- **ESPN live win probability exists only for the week in progress** and has no history, which is why we save our own snapshots.
- **Time of the daily run.** Early morning ET lands after Thursday night, Sunday and Monday night games, so the data makes sense the morning after each.
- **Schedule off the hour on purpose.** GitHub delays scheduled runs under load, most at the start of an hour; a `0 9` run once started ~7 hours late (2026-10-06). The cron is `23 8`, early and off the hour. Manual runs (Actions > Refresh > Run workflow) are never delayed.

## Gotchas
- **dplyr data masking has bitten this project four times.** Inside `filter()`, `mutate()`, `summarise()` and `tibble()`, a data column with the same name as a function argument or an earlier-created column wins. `player_weeks` has a `week` column, and `summarise(points = sum(points), x = sum(points[...]))` reuses the new `points`. Copy arguments to a differently named variable first, and put expressions that need the original column before the one that replaces it.
- **`rsconnect` needs `cpp11` and `progress` installed** to snapshot dependencies; they're listed in `DESCRIPTION` for that reason. `DESCRIPTION` is also what the CI job installs packages from, so add new packages there.
- **plotly drops subtitles and captions**, so explanatory text for the leverage chart is in the UI, not the plot.
- **Windows line endings:** git checks files out with CRLF on this machine, which can break multi-line `sed`/`perl` edits. Prefer exact-text edits.
- **`app/data` and `app/config.R` are generated copies** written by `update_data.R`, so edit `data/` and `config.R`.
- **Re-reading our own CSVs can change column types.** `read_csv` turns ISO timestamps into datetimes, which broke appending to the saved odds snapshots (fixed 2026-10-06). When a build step reads a file it also writes, set `col_types` explicitly. Local tests can miss this if the run happens to skip the append, so test the changed-data path too.
- **gt's `text_transform()` runs its `fn` at render time**, not when called. A closure built in a `for` loop sees the loop variable's last value, which put the final week's W/L on every week of the Weekly Scores table (fixed 2026-11-30). Build each `fn` with a factory that calls `force()`.
- **Merging to `main`** is done by the repo owner on GitHub. Work happens on a branch plus pull request.

## Possible to-dos
- [ ] **Playoff weeks (15-16).** Check the app when they happen: scoreboard, weekly summary and sims past week 14 haven't run on real data. The sim stops at the regular season plus a 4-team bracket; real playoff results are not shown specially.
- [ ] **Distribution of Points chart** (Luke's companion to the win distribution).
- [ ] **All-Stars ranking** by Luke's 67% total points / 33% PPG z-score blend, if total points alone favors players with more games.
- [ ] **Game-day runs.** Extra cron runs on Sunday and Monday and Thursday evenings would capture live odds during games (each run takes a few minutes and redeploys).
- [ ] **Check the projection weight.** After a few more weeks, compare how well the 100% to 20% ramp predicts results versus other weights.
- [ ] **More of Luke's tabs**, if wanted: Trades/Free Agents, Draft Analysis, Points Trends, Rolling Averages.
- [ ] **Chat bot** (`archive/chat_bot/`): not ported; revive if wanted.
- [ ] **Next season.** Change `config$season`, then confirm the league id, schedule and `config$playoff_weeks`. History would need extra seasons loaded; the app currently reads only one.
- [ ] **Tidy.** Delete merged branches (`football-port`, `fix-deploy-deps`, `live-win-prob`) and the stale local `rsconnect/` folder with Luke's old RPubs records (gitignored).

## Settled
- The repo is public (2026-11-30). Luke's Google auth token file (`.secrets/…`, from the initial snapshot) and league members' full names were removed from the git history first, which changed every commit id. `.secrets/` and `.claude/settings.json` are gitignored.
- **Owner names are first names only** (`get_teams()` in `data/scrape_espn.R`), since the data is committed to a public repo.
