### Exports the Weekly Summary tables as PNGs (for sharing outside the app)
###
### Usage (run from the project root, after update_data.R):
###   source('figures/weekly_summary.R')
###   make_weekly_summary(week = 3)

library(dplyr)
library(tidyr)
library(readr)
library(purrr)
library(glue)
library(gt)

source('config.R')
source('app/tables.R')

make_weekly_summary <- function(week, season = config$season) {
  message(glue('Building Week {week} summary for {season}...'))

  stats_dir <- glue('data/stats/{season}')
  teams <- read_csv(glue('{stats_dir}/teams_{season}.csv'), show_col_types = F)
  team_points <- read_csv(glue('{stats_dir}/team_points_{season}.csv'), show_col_types = F)
  player_weeks <- read_csv(glue('{stats_dir}/player_weeks_{season}.csv'), show_col_types = F)
  schedule <- read_csv(glue('{stats_dir}/schedule_{season}.csv'), show_col_types = F)
  historical_odds <- read_csv(glue('data/playoff_odds/historical_playoff_odds_{season}.csv'), show_col_types = F)

  if(!week %in% team_points$matchup_id) {
    stop(glue('No data found for week {week} in season {season}.'))
  }

  out_dir <- glue('figures/weekly_summary/{season}')
  if(!dir.exists(out_dir)) {
    dir.create(out_dir, recursive = T)
  }

  tables <-
    list('scoreboard' = list(make_scoreboard_table(team_points, teams, week, season, schedule), 1200),
         'standings' = list(make_week_standings_table(team_points, historical_odds, teams, week, season), 1600),
         'performers' = list(make_top_performers_table(player_weeks, teams, week, season), 1400))

  iwalk(tables, ~{
    message(glue('  Saving {.y}...'))
    gtsave(.x[[1]], glue('{out_dir}/week_{week}_{.y}.png'), vwidth = .x[[2]], expand = 10)
  })

  message(glue('Done! Files saved to {out_dir}'))
  invisible(map(tables, 1))
}
