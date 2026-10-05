### Stage 4 input: empirical per-opportunity fantasy-point distributions --
### "if a player gets one more PA / makes one more start / makes one more
### relief appearance, how many points does that produce?" These feed the
### remaining-production projection in win_prob.R (see build_remaining_
### opportunity.R for HOW MANY opportunities are left; this script is only
### about what EACH opportunity is worth).
###
### Computed from the FULL-SEASON pbp (pbp_events/pbp_moments), not from
### timeline_<season>.csv. The timeline only covers PAs by players who were
### fantasy-rostered during that SPECIFIC matchup week -- restricting to that
### would shrink the sample a lot and mix in "was this player unusually hot
### that particular week" noise.
###
### --- Roster-population filter (NOT restricted to a specific week) -----------
### The full field of every MLB player is still the WRONG population, though:
### a 12-team league's rosterable pool is talent-selected -- a manager only
### rosters/starts a player worth starting, so the average ROSTERED start is
### better than the average of all ~750 MLB pitchers' starts (many of whom
### never get fantasy-rostered by anyone all year). Same logic applies to
### batters, just less extreme (offensive talent has more parity/streakiness
### than the SP pool, and bench/waiver-wire hitters still see real PAs).
### Filtered here to any (player, game-date) where daily_stats_<season>.csv
### shows that player `in_lineup` for SOME team that day -- i.e. an actual
### manager, at some point across the whole league and season, chose to start
### him. This is population membership (which games count), not scoring
### (points still come only from pbp, never from daily_stats' own totals) --
### the same distinction build_timeline.R already draws for roster membership.
### Pitchers use two different in_lineup checks matching the fantasy scoring
### rules' own start/relief distinction: `start` bucket requires the true SP
### slot AND ESPN's own start flag TRUE (an ESPN-recognized start, excluding
### cap-denied starts); `relief` bucket only requires being rostered as a
### pitcher that day (any pitcher lineup slot), since a rostered reliever's
### appearances are relief regardless of which specific slot he's parked in.
###
### Confirmed directly (2023-2026): this matters far more for pitching than
### batting, as expected -- restricting to the rostered pool raises mean base
### points per start by ~20% (9.48 -> 11.4) and per relief appearance by ~12%
### (2.17 -> 2.42), while batting's per-PA slot means shift only modestly
### (+0.02 to +0.04 per slot). The SP pool is far more talent-selected by
### fantasy rostering than the batting pool.
###
### --- Batting order slot -----------------------------------------------------
### pbp_moments has no MLB batting-order field (lineup_id elsewhere in this
### project is ESPN's fantasy ROSTER slot -- an unrelated concept). Batting
### order is derived directly from play sequence: the away team always bats in
### 'top' and the home team always bats in 'bottom' for the WHOLE game, so
### (game_id, half) is a stable team-at-bat sequence across all 9 innings.
### slot = ((PA's rank within that sequence, by end_time) - 1) %% 9 + 1. This
### is a purely positional definition (not tied to a specific human batter),
### which is exactly what's needed for a "how many more times will slot k bat"
### table -- a pinch hitter taking over mid-game inherits the slot he entered
### in, automatically, with no substitution-tracking needed.
###
### --- Per-PA point attribution -----------------------------------------------
### A batter's OWN stat events (hit type, BB, K, HBP, RBI, SF, GIDP, CS, error)
### are recorded on his OWN at_bat moment (mlbam_id == that moment's
### batter_id), so those attribute cleanly to the exact PA they happened in.
### 'run' (run scored) is the one stat that does NOT: a runner already on base
### can score on a LATER batter's hit, so the run event's moment_id belongs to
### a DIFFERENT batter, with mlbam_id == the scoring runner. There's no clean
### single PA to pin that to. Known, deliberate simplification: a player's
### total "run scored" points for a game are spread EVENLY across his own PAs
### that game, rather than assigned to one specific PA. This preserves the
### correct total per-game production and PA count (so the long-run mean is
### unbiased), at the cost of slightly understating true PA-to-PA variance
### within a single game -- acceptable since Stage 4 sums many PAs across a
### remaining week, where the CLT increasingly washes out per-PA smoothing.
###
### --- Shrinkage ---------------------------------------------------------------
### Slot-level distributions are the prior; each player's own per-PA rate is
### blended toward his slot's mean with weight n_PA/(n_PA + K), K chosen so a
### player needs a real sample (not a handful of PAs) to move materially off
### the slot prior -- protects call-ups/thin-sample players from a noisy
### personal estimate (README's stated default: role-bucketed + per-player
### adjustment, shrinkage-heavy for thin samples).
###
### Run: Rscript real_time_probability/4_win_prob/build_production_distributions.R
### Writes: data/prod_dist_batting.csv, data/prod_dist_batting_slots.csv,
###         data/prod_dist_pitching.csv
suppressMessages(library(tidyverse))
library(here)
library(glue)

data_dir <- here('real_time_probability/data')
seasons <- c(2023, 2024, 2025, 2026)
shrinkage_k <- 50  ## ~2 weeks of a starter's PAs; see header note

scoring <- read_csv(file.path(data_dir, 'scoring_rules.csv'), show_col_types = FALSE)
bat_weights <- scoring %>% filter(role == 'bat', unit == 'per_occurrence') %>% select(stat, points)
pit_weights <- scoring %>% filter(role == 'pit', unit == 'per_occurrence') %>% select(stat, points)
crosswalk <- read_csv(file.path(data_dir, 'id_crosswalk.csv'), show_col_types = FALSE) %>%
  filter(resolved) %>% select(mlbam_id, espn_id)

### roster population per season: which (player, game-date) pairs count as
### "rostered in our league" -- shared with build_remaining_opportunity.R's
### rest-of-start sampler, see roster_population.R for the full rationale.
source(here('real_time_probability/4_win_prob/roster_population.R'))
roster_pop <- map(seasons, build_roster_population) %>% set_names(seasons)

### --- per-season batting PA-level build ---------------------------------------
build_batting_one_season <- function(season) {
  moments <- read_csv(file.path(data_dir, glue('pbp_moments_{season}.csv')), show_col_types = FALSE,
                       col_types = cols('game_date' = col_character(), .default = col_guess()))
  events <- read_csv(file.path(data_dir, glue('pbp_events_{season}.csv')), show_col_types = FALSE,
                      col_types = cols('game_date' = col_character(), .default = col_guess()))

  ## slot must be ranked across the FULL game's at-bat sequence (every batter,
  ## rostered or not) -- ranking only the rostered subset would skip
  ## unrostered batters and misnumber the slots. The roster-population filter
  ## is applied AFTER slot assignment, as a separate step below.
  pa_moments <-
    moments %>%
    filter(kind == 'at_bat', !is.na(batter_id)) %>%
    arrange(game_id, half, end_time) %>%
    group_by(game_id, half) %>%
    mutate('pa_seq' = row_number(), 'slot' = ((pa_seq - 1) %% 9) + 1) %>%
    ungroup() %>%
    inner_join(roster_pop[[as.character(season)]]$batters,
               by = c('batter_id' = 'mlbam_id', 'game_date')) %>%
    select(game_id, moment_id, 'mlbam_id' = batter_id, slot)

  ## own-moment stat points (everything except 'run' -- see header)
  own_moment_points <-
    events %>%
    filter(role == 'bat', stat != 'run') %>%
    inner_join(bat_weights, by = 'stat') %>%
    mutate('pts' = n * points) %>%
    group_by(game_id, moment_id, mlbam_id) %>%
    summarise('own_pts' = sum(pts), .groups = 'drop')

  ## run-scored points, spread evenly across that player's PAs in the game
  run_points_per_game <-
    events %>%
    filter(role == 'bat', stat == 'run') %>%
    inner_join(bat_weights, by = 'stat') %>%
    mutate('pts' = n * points) %>%
    group_by(game_id, mlbam_id) %>%
    summarise('run_pts_total' = sum(pts), .groups = 'drop')

  pa_counts_per_game <-
    pa_moments %>%
    count(game_id, mlbam_id, name = 'n_pa')

  run_points_per_pa <-
    run_points_per_game %>%
    inner_join(pa_counts_per_game, by = c('game_id', 'mlbam_id')) %>%
    mutate('run_pts_per_pa' = run_pts_total / n_pa) %>%
    select(game_id, mlbam_id, run_pts_per_pa)

  pa_moments %>%
    left_join(own_moment_points, by = c('game_id', 'moment_id', 'mlbam_id')) %>%
    left_join(run_points_per_pa, by = c('game_id', 'mlbam_id')) %>%
    mutate('own_pts' = replace_na(own_pts, 0), 'run_pts_per_pa' = replace_na(run_pts_per_pa, 0),
           'pa_points' = own_pts + run_pts_per_pa, 'season' = season) %>%
    select(game_id, mlbam_id, slot, pa_points, season)
}

pa_level <- map_dfr(seasons, build_batting_one_season)

## slot-level prior: mean/var of a single PA's points, by batting-order slot
slot_dist <-
  pa_level %>%
  group_by(slot) %>%
  summarise('n_pa' = n(), 'mean_pts' = mean(pa_points), 'var_pts' = var(pa_points), .groups = 'drop')

## per-player rate + shrinkage weight toward his slot's mean. A player can
## bat from more than one slot across games (lineup changes) -- use his most
## common (modal) slot as the single bucket for shrinkage, since that's the
## slot his projected future PAs will most likely draw from.
player_modal_slot <-
  pa_level %>%
  count(mlbam_id, slot) %>%
  group_by(mlbam_id) %>%
  slice_max(n, n = 1, with_ties = FALSE) %>%
  ungroup() %>%
  select(mlbam_id, 'modal_slot' = slot)

player_dist <-
  pa_level %>%
  group_by(mlbam_id) %>%
  summarise('n_pa' = n(), 'player_mean_pts' = mean(pa_points), 'player_var_pts' = var(pa_points),
            .groups = 'drop') %>%
  left_join(player_modal_slot, by = 'mlbam_id') %>%
  left_join(slot_dist %>% select(slot, 'slot_mean_pts' = mean_pts, 'slot_var_pts' = var_pts),
            by = c('modal_slot' = 'slot')) %>%
  mutate('shrink_w' = n_pa / (n_pa + shrinkage_k),
         'shrunk_mean_pts' = shrink_w * player_mean_pts + (1 - shrink_w) * slot_mean_pts,
         ## variance stays at the slot level (a thin per-player sample gives an
         ## unreliable variance estimate long before the mean stabilizes) --
         ## the mean is what shrinkage targets; the spread of outcomes around
         ## it is assumed to follow the role/slot norm regardless of skill.
         'shrunk_var_pts' = slot_var_pts) %>%
  select(mlbam_id, modal_slot, n_pa, player_mean_pts, shrunk_mean_pts, shrunk_var_pts)

write_csv(slot_dist, file.path(data_dir, 'prod_dist_batting_slots.csv'))
write_csv(player_dist, file.path(data_dir, 'prod_dist_batting.csv'))

message(glue('batting: {nrow(pa_level)} PAs across {n_distinct(pa_level$mlbam_id)} batters, ',
             'seasons {paste(seasons, collapse = \", \")}'))
message('per-PA points by slot:')
print(slot_dist %>% mutate(across(c(mean_pts, var_pts), ~round(.x, 3))))

### --- pitching: base (non-bonus) per-opportunity points -----------------------
### QS/CG/SHO/save/hold/blown_save are already modeled by Stage 3
### (3_pitcher_ev/pitcher_ev.R) -- this is only the BASE line (outs, hits
### allowed, ER, BB, HBP, K, WP, balk, pickoff), bucketed by role (start vs
### relief) so it can be summed with the Stage 3 bonus EV downstream in
### win_prob.R without double-counting.
build_pitching_one_season <- function(season) {
  events <- read_csv(file.path(data_dir, glue('pbp_events_{season}.csv')), show_col_types = FALSE,
                      col_types = cols('game_date' = col_character(), .default = col_guess()))
  pitchers <- read_csv(file.path(data_dir, glue('pbp_pitchers_{season}.csv')), show_col_types = FALSE,
                        col_types = cols('game_date' = col_character(), .default = col_guess()))

  base_pts_by_appearance <-
    events %>%
    filter(role == 'pit') %>%
    inner_join(pit_weights, by = 'stat') %>%
    mutate('pts' = n * points) %>%
    group_by(game_id, mlbam_id) %>%
    summarise('base_pts' = sum(pts), .groups = 'drop')

  appearances <-
    pitchers %>%
    select(game_id, mlbam_id, game_date, mlb_gs, outs) %>%
    left_join(base_pts_by_appearance, by = c('game_id', 'mlbam_id')) %>%
    mutate('base_pts' = replace_na(base_pts, 0), 'role_bucket' = if_else(mlb_gs == 1, 'start', 'relief'),
           'season' = season)

  pop <- roster_pop[[as.character(season)]]
  bind_rows(
    appearances %>% filter(role_bucket == 'start') %>%
      inner_join(pop$starts, by = c('mlbam_id', 'game_date')),
    appearances %>% filter(role_bucket == 'relief') %>%
      inner_join(pop$relief, by = c('mlbam_id', 'game_date')))
}

pitching_appearances <- map_dfr(seasons, build_pitching_one_season)

pitching_dist <-
  pitching_appearances %>%
  group_by(role_bucket) %>%
  summarise('n_appearances' = n(), 'mean_base_pts' = mean(base_pts), 'var_base_pts' = var(base_pts),
            'mean_outs' = mean(outs), 'mean_pts_per_out' = sum(base_pts) / sum(outs), .groups = 'drop')

write_csv(pitching_dist, file.path(data_dir, 'prod_dist_pitching.csv'))

message('\nbase (non-bonus) points per appearance:')
print(pitching_dist %>% mutate(across(where(is.numeric), ~round(.x, 3))))
