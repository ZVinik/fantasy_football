library(jsonlite)
library(tidyverse)
library(glue)
library(lubridate)

source('config.R')
source('helpers.R')
source('data/scrape_espn.R')
source('data/simulate.R')
source('data/lineups.R')

params <-
  list('season' = config$season,
       'nsims' = config$nsims)

stats_dir <- glue('data/stats/{params$season}')
if(!dir.exists(stats_dir)) {
  dir.create(stats_dir, recursive = T)
}

params$matchup_id <- get_current_week(params$season)
reg_season <- config$reg_season_weeks

### Teams
teams <- get_teams(params$season)
write_csv(teams, glue('{stats_dir}/teams_{params$season}.csv'))

### Schedule and player-level points
weeks <- map(1:params$matchup_id, get_week, season = params$season)

schedule <-
  map_dfr(weeks, 'schedule') %>%
  mutate('complete' = winner != 'UNDECIDED') %>%
  left_join(select(teams, 'home_team_id' = team_id, 'home_team' = team), by = 'home_team_id') %>%
  left_join(select(teams, 'away_team_id' = team_id, 'away_team' = team), by = 'away_team_id')

player_weeks <-
  map_dfr(weeks, 'players') %>%
  left_join(select(schedule, matchup_id, complete) %>% distinct(), by = 'matchup_id')

write_csv(schedule, glue('{stats_dir}/schedule_{params$season}.csv'))
write_csv(player_weeks, glue('{stats_dir}/player_weeks_{params$season}.csv'))

### Team points by week (total, by position, bench)
team_week_pos <-
  player_weeks %>%
  filter(starter) %>%
  ### FLEX points count toward the player's own position
  mutate('pos_group' = position) %>%
  group_by(team_id, matchup_id, pos_group) %>%
  summarise('points' = sum(points, na.rm = T)) %>%
  ungroup() %>%
  pivot_wider(names_from = pos_group,
              values_from = points,
              names_prefix = 'pts_',
              values_fill = 0) %>%
  rename_with(~gsub('/', '', .x))

team_week_other <-
  player_weeks %>%
  group_by(team_id, matchup_id) %>%
  summarise('live_points' = sum(points[starter], na.rm = T),
            'proj_points' = sum(proj_points[starter], na.rm = T),
            'bench_points' = sum(points[lineup_slot == 'Bench'], na.rm = T)) %>%
  ungroup() %>%
  left_join(get_optimal_points(player_weeks), by = c('team_id', 'matchup_id'))

team_points <-
  bind_rows(
    schedule %>%
      transmute(matchup_id, game_id, complete, 'team_id' = home_team_id, 'total_points' = home_total_points,
                'opp_id' = away_team_id, 'opp_points' = away_total_points),
    schedule %>%
      transmute(matchup_id, game_id, complete, 'team_id' = away_team_id, 'total_points' = away_total_points,
                'opp_id' = home_team_id, 'opp_points' = home_total_points)
  ) %>%
  left_join(select(teams, team_id, team), by = 'team_id') %>%
  left_join(select(teams, 'opp_id' = team_id, 'opp' = team), by = 'opp_id') %>%
  left_join(team_week_pos, by = c('team_id', 'matchup_id')) %>%
  left_join(team_week_other, by = c('team_id', 'matchup_id')) %>%
  ### ESPN reports 0 until a week is final; live_points holds the in-progress total
  mutate('total_points' = ifelse(complete, total_points, NA),
         'opp_points' = ifelse(complete, opp_points, NA)) %>%
  group_by(matchup_id) %>%
  mutate('overall_rank' = rank(desc(total_points), ties.method = 'average')) %>%
  ungroup() %>%
  arrange(matchup_id, game_id)

write_csv(team_points, glue('{stats_dir}/team_points_{params$season}.csv'))

### Expected standings (completed regular season weeks only)
exp_standings <-
  team_points %>%
  filter(complete, matchup_id <= reg_season) %>%
  group_by(team_id, team) %>%
  summarise('win' = sum(total_points > opp_points) + 0.5 * sum(total_points == opp_points),
            'loss' = sum(total_points < opp_points) + 0.5 * sum(total_points == opp_points),
            'points_for' = sum(total_points),
            'points_against' = sum(opp_points),
            'exp_win' = sum((config$n_teams - overall_rank)/(config$n_teams - 1)),
            'avg_points' = mean(total_points),
            'sd_points' = sd(total_points)) %>%
  ungroup() %>%
  mutate('exp_loss' = win + loss - exp_win,
         'win_pct' = win/(win + loss),
         'luck' = win - exp_win) %>%
  left_join(select(teams, team_id, abbreviation, logo, owner), by = 'team_id') %>%
  arrange(desc(win), desc(points_for)) %>%
  mutate('rank' = row_number())

write_csv(exp_standings, glue('{stats_dir}/exp_standings_{params$season}.csv'))

### Playoff simulations
### Full regular season schedule, with points filled in for games already played
sched_all <-
  get_full_schedule(params$season) %>%
  left_join(select(schedule, game_id, home_total_points, away_total_points, complete,
                   ends_with('_win_prob'), ends_with('_live_points'), ends_with('_proj_live')),
            by = 'game_id') %>%
  mutate('complete' = replace_na(complete, F))

weeks_done <- schedule$matchup_id[schedule$complete & schedule$matchup_id <= reg_season]
as_of_max <- ifelse(length(weeks_done) == 0, 0, max(weeks_done))

odds_dir <- 'data/playoff_odds'
if(!dir.exists(odds_dir)) {
  dir.create(odds_dir, recursive = T)
}

### Odds as of the end of each completed week, so the history is rebuilt from scratch each run
historical_odds <- mutate(uniform_odds(teams), 'as_of_week' = 0)
for(w in seq_len(as_of_max)) {
  strength <- get_team_strength(team_points, as_of = w)
  sim <- simulate_season(sched_all, strength, as_of = w, nsims = params$nsims)
  historical_odds <- bind_rows(historical_odds, mutate(summarise_sims(sim, teams), 'as_of_week' = w))
}
write_csv(historical_odds, glue('{odds_dir}/historical_playoff_odds_{params$season}.csv'))

### Current odds (including ESPN's live win probabilities for a week in progress), leverage for the next
### matchup and a sample of simulated seasons for the app. Historical odds above never use live data.
live_week <- as_of_max + 1
live_used <- as_of_max < reg_season & any(sched_all$matchup_id == live_week & !is.na(sched_all$home_win_prob))

if(as_of_max > 0) {
  strength_now <- get_team_strength(team_points, as_of = as_of_max)
  
  team_strength <-
    strength_now %>%
    left_join(select(teams, team_id, team), by = 'team_id')
  write_csv(team_strength, glue('{stats_dir}/team_strength_{params$season}.csv'))
  
  sim_now <- simulate_season(sched_all, strength_now, as_of = as_of_max, nsims = params$nsims, live = live_used)
  current_odds <-
    summarise_sims(sim_now, teams) %>%
    mutate('as_of_week' = as_of_max,
           'live_week' = ifelse(live_used, live_week, NA))
  
  if(as_of_max < reg_season) {
    write_csv(get_leverage(sim_now, teams), glue('{odds_dir}/leverage_{params$season}.csv'))
  }
  
  ### Number of simulated seasons ending with each win total, for the win distribution chart
  tibble('team_id' = rep(sim_now$ids, each = nrow(sim_now$wins)),
         'wins' = round(as.vector(sim_now$wins))) %>%
    count(team_id, wins) %>%
    write_csv(glue('{odds_dir}/win_counts_{params$season}.csv'))
} else {
  current_odds <- mutate(uniform_odds(teams), 'as_of_week' = 0, 'live_week' = NA)
}
write_csv(current_odds, glue('{odds_dir}/current_odds_{params$season}.csv'))

### Keep each live snapshot of the odds (ESPN doesn't keep past win probabilities), so the odds-over-time chart
### can show movement within a week. A snapshot is skipped if nothing has changed since the last one.
snapshot_file <- glue('{odds_dir}/live_odds_snapshots_{params$season}.csv')
### snapshot_time stays text: read_csv would otherwise turn it into a datetime that can't be combined with new rows
snapshots <-
  if(file.exists(snapshot_file)) {
    read_csv(snapshot_file, col_types = cols(snapshot_time = col_character()), show_col_types = F)
  } else {
    NULL
  }
if(live_used) {
  week_games <- filter(sched_all, matchup_id == live_week)
  new_snapshot <-
    current_odds %>%
    mutate('snapshot_time' = format(Sys.time(), tz = 'UTC', '%Y-%m-%d %H:%M:%S'),
           'week_progress' = sum(week_games$home_live_points + week_games$away_live_points)/
             sum(week_games$home_proj_live + week_games$away_proj_live)) %>%
    select(snapshot_time, as_of_week, live_week, week_progress, team_id, team, mean_wins, playoffs, last_place, champ)
  
  unchanged <- FALSE
  if(!is.null(snapshots)) {
    last_snapshot <-
      snapshots %>%
      filter(snapshot_time == max(snapshot_time), live_week == .env$live_week) %>%
      arrange(team_id)
    unchanged <-
      nrow(last_snapshot) == nrow(new_snapshot) &&
      isTRUE(all.equal(last_snapshot$playoffs, arrange(new_snapshot, team_id)$playoffs, tolerance = 1e-6)) &&
      isTRUE(all.equal(last_snapshot$champ, arrange(new_snapshot, team_id)$champ, tolerance = 1e-6))
  }
  if(!unchanged) {
    snapshots <- bind_rows(snapshots, new_snapshot)
  }
}
if(!is.null(snapshots)) {
  write_csv(snapshots, snapshot_file)
}

### All-star teams (season and each week)
all_stars <-
  bind_rows(
    get_all_stars(player_weeks, teams) %>% mutate('week' = NA_integer_),
    map_dfr(unique(player_weeks$matchup_id), ~{
      get_all_stars(filter(player_weeks, matchup_id == .x), teams) %>% mutate('week' = .x)
    })
  )
write_csv(all_stars, glue('{stats_dir}/all_stars_{params$season}.csv'))

### Copy data the app reads into app/ so it can be deployed on its own
app_files <- c(fs::dir_ls(stats_dir, glob = '*.csv'), fs::dir_ls(odds_dir, glob = '*.csv'))
for(f in app_files) {
  fs::dir_create(file.path('app', dirname(f)))
  fs::file_copy(f, file.path('app', f), overwrite = T)
}
fs::file_copy('config.R', 'app/config.R', overwrite = T)
