library(shiny)
library(dplyr)
library(tidyr)
library(readr)
library(ggplot2)
library(glue)
library(purrr)
library(gt)

options(readr.show_col_types = F)
options(dplyr.summarise.inform = F)

source('config.R')
source('tables.R')

### Custom ggplot theme
theme_set(theme_bw() +
            theme(plot.title = element_text(size = 20, hjust = 0.5),
                  axis.title = element_text(size = 16),
                  axis.text = element_text(size = 14),
                  plot.subtitle = element_text(size = 16, hjust = 0.5),
                  strip.text = element_text(size = 12),
                  legend.position = 'none'))

season <- config$season
stats_dir <- glue('data/stats/{season}')

### Load in all data (built by update_data.R)
read_stats <- function(name) {
  read_csv(glue('{stats_dir}/{name}_{season}.csv'))
}

teams <- read_stats('teams')
team_points <- read_stats('team_points')
schedule <- read_stats('schedule')
exp_standings <- read_stats('exp_standings')
team_strength <- read_stats('team_strength')
player_weeks <- read_stats('player_weeks')
all_stars <- read_stats('all_stars')

historical_odds <- read_csv(glue('data/playoff_odds/historical_playoff_odds_{season}.csv'))
current_odds <- read_csv(glue('data/playoff_odds/current_odds_{season}.csv'))
### Saved live odds from games in progress (may not exist yet)
snapshot_file <- glue('data/playoff_odds/live_odds_snapshots_{season}.csv')
live_snapshots <- if(file.exists(snapshot_file)) read_csv(snapshot_file) else NULL
win_counts <- read_csv(glue('data/playoff_odds/win_counts_{season}.csv'))
leverage <- read_csv(glue('data/playoff_odds/leverage_{season}.csv'))

### Weeks with data. The latest week may still be in progress
weeks_avail <- sort(unique(team_points$matchup_id))
weeks_complete <- sort(unique(team_points$matchup_id[team_points$complete]))
latest_week <- max(weeks_avail)
as_of_max <- max(historical_odds$as_of_week)
week_choices <- setNames(rev(weeks_avail),
                         paste0('Week ', rev(weeks_avail), ifelse(rev(weeks_avail) %in% weeks_complete, '', ' (in progress)')))

proj_weight <- round(100 * team_strength$proj_weight[1])
data_updated <- format(file.mtime(glue('{stats_dir}/team_points_{season}.csv')), '%b %d, %Y')
