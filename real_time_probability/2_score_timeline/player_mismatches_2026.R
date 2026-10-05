### Player-by-player mismatch report: every player whose per-matchup point
### total from the Stage 2 timeline doesn't exactly match ESPN's own recorded
### daily_stats total. Meant for manual spot-checking against ESPN (e.g. for
### late stat corrections outside ESPN's 7-day edit window) rather than
### chasing each one interactively.
### Run: Rscript real_time_probability/2_score_timeline/player_mismatches_2026.R
### Writes: real_time_probability/data/player_mismatches_2026.csv
suppressMessages(library(tidyverse))
library(here)
library(glue)

data_dir <- here('real_time_probability/data')
season <- 2026

tl <- read_csv(file.path(data_dir, glue('timeline_{season}.csv')), show_col_types = FALSE)
daily <- read_csv(here(glue('data/stats/{season}/daily_stats_{season}.csv')), show_col_types = FALSE)
df_start <- read_csv(here('data/df_start.csv'), show_col_types = FALSE) %>% filter(season == !!season)
matchups_covered <- sort(unique(tl$matchup_id))

season_opening_day <- as.Date('2026-03-25')
sp_to_date_all <- tibble('scoring_period_id' = 1:max(df_start$end_period)) %>%
  mutate('game_date' = season_opening_day + scoring_period_id - 1)

## per matchup-team-player, find the SPECIFIC day(s) inside the matchup where
## my day total and ESPN's day total disagree, so a mismatch can be checked
## against ESPN's actual game log for that date instead of the whole week
mine_daily <-
  tl %>%
  group_by(matchup_id, team_id, espn_id, player, game_date) %>%
  summarise('mine_pts' = sum(moment_points), .groups = 'drop') %>%
  mutate('game_date' = as.Date(game_date))

espn_daily <-
  daily %>%
  filter(matchup_id %in% matchups_covered, in_lineup) %>%
  left_join(sp_to_date_all, by = 'scoring_period_id') %>%
  select(matchup_id, team_id, 'espn_id' = player_id, player, game_date, 'espn_pts' = points)

day_gaps <-
  full_join(mine_daily, espn_daily, by = c('matchup_id', 'team_id', 'espn_id', 'player', 'game_date')) %>%
  mutate(across(c(mine_pts, espn_pts), ~replace_na(.x, 0)), 'day_gap' = espn_pts - mine_pts) %>%
  filter(abs(day_gap) > 0.01)

## roll the flagged days back up to one row per player-matchup, listing every
## mismatched date and the week's overall gap
mismatches <-
  day_gaps %>%
  group_by(matchup_id, team_id, espn_id, player) %>%
  summarise('mismatched_dates' = paste(format(game_date, '%Y-%m-%d'), collapse = '; '),
            'total_gap' = sum(day_gap), .groups = 'drop') %>%
  arrange(matchup_id, desc(abs(total_gap)))

write_csv(mismatches, file.path(data_dir, glue('player_mismatches_{season}.csv')))

message(glue('{nrow(mismatches)} player-matchup mismatches across {length(matchups_covered)} matchups'))
print(mismatches, n = Inf, width = Inf)
