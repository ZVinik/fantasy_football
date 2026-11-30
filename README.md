# TMT Fantasy Football

An automated analytics site for my 10-team ESPN fantasy football league. Every morning during the season it pulls the latest data from ESPN, runs 10,000 simulations of the rest of the season, and publishes advanced stats, playoff odds and weekly recaps to a public R Shiny app.

**Live app:** https://noname1101.shinyapps.io/tmt_fantasy_football/

Built in R (tidyverse, Shiny, gt, ggplot2, plotly), deployed to shinyapps.io, and refreshed by a scheduled GitHub Actions workflow.

## What it shows

| Tab | Contents |
| --- | --- |
| **Stats** | Standings with expected wins and "luck" (actual minus expected wins), points by position, a weekly scores heatmap, and a schedule-luck matrix showing each team's record against every other team's schedule. |
| **Season Simulations** | Playoff, title and last-place odds, how those odds have moved week by week, each team's distribution of final win totals, and a "leverage" chart showing how much this week's game swings each team's playoff odds. |
| **Weekly Summary** | Scoreboard with ESPN's live win probability for games in progress, the week's standings and top performers. |
| **MVPs** | All-Star teams by position, best single games, position leaders and lineup efficiency (points scored vs. the best possible lineup). |

## How it works

```
ESPN Fantasy API ──> update_data.R ──> CSVs in data/ ──> Shiny app in app/ ──> shinyapps.io
   (scrape)          (build + simulate)                  (tables & charts)      (daily deploy)
```

1. **Scrape.** `data/scrape_espn.R` reads the league's public ESPN API endpoints: teams, schedule, and every player's weekly points and projections.
2. **Build stats.** `update_data.R` turns those into team-level tables: points by position, expected standings, optimal lineups and All-Star teams.
3. **Simulate.** `data/simulate.R` plays out the rest of the season 10,000 times, including the playoff bracket.
4. **Publish.** `.github/workflows/refresh.yml` runs every morning, September through January. It rebuilds the data, commits it if anything changed, and redeploys the app. Deploy credentials are stored as GitHub Actions secrets, never in the code.

### The simulation model

Each team's score in a future week is drawn from a normal distribution:

- **Mean:** a blend of the team's season average (shrunk toward the league average to avoid overreacting to a few games) and ESPN's projection for the team's current starting lineup. Early in the season the projection gets all the weight; that weight ramps down to 20% by week 10, as the team's own results become more informative.
- **Spread:** the week-to-week standard deviation, pooled across the league and anchored to a prior while there is little data.
- **Uncertainty in team strength:** each simulated season also draws each team's underlying strength, so early-season odds stay appropriately wide.
- **Games in progress:** decided using ESPN's live win probability and projected final scores.

Playoff seeding follows the league rules: wins first, then total points.

## Running it locally

Requires R and the packages listed in [DESCRIPTION](DESCRIPTION).

```r
source('update_data.R')   # scrape ESPN, run the simulations, write data/ and app/data/
shiny::runApp('app')      # open the app locally

# Optional: export the weekly summary tables as PNG images
source('figures/weekly_summary.R')
make_weekly_summary(week = 3)
```

To point it at a different public ESPN league, edit the league ID, team count and playoff format in [config.R](config.R).

## Project layout

```
config.R             League settings: league ID, teams, playoff format, lineup slots, model parameters
update_data.R        Main data build: scrape, compute stats, run simulations
helpers.R            Shared helper functions
data/                Scraping (scrape_espn.R), simulation (simulate.R) and lineup (lineups.R) code, plus the generated CSVs
app/                 Shiny app: ui.R, server.R, and tables.R (every table and chart)
figures/             Exports the weekly summary as images
deploy.R             Deploys the app to shinyapps.io (used locally and in CI)
.github/workflows/   Daily refresh and deploy job
archive/             Earlier experiments that are not part of the live app (see below)
NOTES.md             Development log: design decisions, gotchas and to-dos
```

## Credits

This project started as a fork of [Luke Benz's fantasy baseball site](https://github.com/lbenz730/fantasy_baseball), whose table and chart designs inspired many of the visuals here. I rebuilt it for football: a new ESPN scraper, data pipeline and simulation model, a new Shiny app, live win probability, and automated daily deploys. The code in `archive/` (a league chat bot and in-game win probability models for baseball) is from the original project and is kept for reference only.
