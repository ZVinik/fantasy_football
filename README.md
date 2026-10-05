# TMT Fantasy Football
Scrapes our public ESPN fantasy football league (ID 1938674641) to build advanced stats, playoff simulations, weekly summaries and MVP graphics in an R Shiny app. Forked from [lbenz730/fantasy_baseball](https://github.com/lbenz730/fantasy_baseball) and ported to football.

See [NOTES.md](NOTES.md) for a project log, decisions, gotchas and to-dos.

## Status
- [x] Phase 0: strip baseball-specific code, add `config.R`
- [x] Phase 1: data build (teams, schedule, weekly and positional points, expected standings)
- [x] Phase 2: playoff/season simulations
- [x] Phase 3: Shiny app (Stats, Season Simulations, Weekly Summary, MVPs)
- [x] Phase 4a: shinyapps.io deploy: https://noname1101.shinyapps.io/tmt_fantasy_football/
- [x] Phase 4b: daily refresh (Sep-Jan) in `.github/workflows/refresh.yml`: rebuild data, commit, redeploy. Needs repo secrets NAME, TOKEN, SECRET

## Running it
```r
source('update_data.R')   # scrape ESPN, run simulations, write data/ and copy what the app needs to app/data/
shiny::runApp('app')      # view the app
source('figures/weekly_summary.R'); make_weekly_summary(week = 3)   # export the weekly summary tables as PNGs
```

## Layout
* __config.R__: League constants (league ID, team count, playoff format, lineup slots, simulation settings)
* __update_data.R__: Data build
* __helpers.R__: Helper functions for the build
* __data/__: Build functions (`scrape_espn.R`, `simulate.R`, `lineups.R`); build output goes to `data/stats/` and `data/playoff_odds/`
* __app/__: Shiny app (`ui.R`, `server.R`, `global.R`, `tables.R` for all tables/plots). Self-contained for deploy: `app/data/` and `app/config.R` are copies written by `update_data.R`
* __figures/weekly_summary.R__: Exports the weekly summary tables as PNGs
* __archive/__: Parked code not in use (`chat_bot/`, `win_probability/` for in-matchup win probability models)

## League
10 teams, one division, H2H PPR points. 14-week regular season, 4-team playoff (weeks 15-16), seeded by record then points for.

## Simulations
Each team's weekly score is a normal draw. The mean blends a shrunk season average with ESPN's projection for the team's current starters (projection weight goes from 100% before week 1 down to 20% after week 10); the SD is pooled across the league. See `data/simulate.R` and `config$sim`.

## Deploying
```r
source('update_data.R')                       # refresh the data in app/data/
rsconnect::deployApp('app', appName = 'tmt_fantasy_football', account = 'noname1101', forceUpdate = TRUE)
```
Needs a shinyapps.io account configured with `rsconnect::setAccountInfo()` (token and secret from shinyapps.io > Account > Tokens).

## Live win probability
While a week is in progress, ESPN publishes a live win probability and projected final score for each matchup (only for the current week, with no history). `update_data.R` saves them in the schedule file, the Weekly Summary scoreboard shows the leader's win probability, and the current odds (`data/playoff_odds/current_odds_YYYY.csv`, used by the Stats and Season Simulations tabs) simulate games in progress from them instead of from team strength. The odds-over-time history only uses completed weeks.

Each run that has games in progress also saves a snapshot of the live odds to `data/playoff_odds/live_odds_snapshots_YYYY.csv` (skipped if nothing changed). The odds-over-time chart plots them as hollow points between the completed weeks, placed by how far through the week the games are.
