### Stage 4 input: HOW MANY opportunities are left, driven by live game state
### -- not a per-day rate. A batter due up in the 8th inning has ~0 PAs left
### in that game; the same batting-order slot in the 1st has ~4. This is the
### core minute-by-minute reactivity of the win-probability engine (see
### build_production_distributions.R for what EACH opportunity is worth; this
### script is only about how many are left).
###
### Three pieces:
###   (a) remaining-PA table for an in-progress batter, keyed on live state
###   (b) rest-of-start sampler for an in-progress pitcher, keyed on live state
###   (c) future-games-per-team lookup, for games not yet started this week
###
### Run: Rscript real_time_probability/4_win_prob/build_remaining_opportunity.R
### Writes: data/remaining_pa_table.csv, data/rest_of_start_table.csv
suppressMessages(library(tidyverse))
library(here)
library(glue)

data_dir <- here('real_time_probability/data')
seasons <- c(2023, 2024, 2025, 2026)

scoring <- read_csv(file.path(data_dir, 'scoring_rules.csv'), show_col_types = FALSE)
pit_weights <- scoring %>% filter(role == 'pit', unit == 'per_occurrence') %>% select(stat, points)
crosswalk <- read_csv(file.path(data_dir, 'id_crosswalk.csv'), show_col_types = FALSE) %>%
  filter(resolved) %>% select(mlbam_id, espn_id)
## roster population -- see roster_population.R; part (b) needs the same
## "rostered starter" population Component 2 already defined.
source(here('real_time_probability/4_win_prob/roster_population.R'))
roster_pop <- map(seasons, build_roster_population) %>% set_names(seasons)

### --- (a) remaining-PA table ---------------------------------------------------
### "How many PAs are left in a half-inning-sequence from state X" is a pure
### baseball-SCHEDULING fact (batting order cycles regardless of who's
### fantasy-rostered), unlike Component 2's per-PA POINTS distribution (which
### needed the roster-population filter because production RATE differs by
### talent). No roster filter here -- every real MLB half-inning-sequence
### across 2023-2026 counts.
###
### Slot is derived the same way as build_production_distributions.R: the away
### team always bats in 'top' and home in 'bottom' for the WHOLE game, so
### (game_id, half) is one continuous batting-order sequence across all 9+
### innings; slot = ((PA rank in that sequence - 1) %% 9) + 1.
###
### The live state key is (inning, half, outs_before, slot) -- outs_before is
### the out count WITHIN THE CURRENT inning-half (resets each half-inning,
### unlike the continuous slot-numbering sequence). Extra innings (10+) are
### collapsed into a single 'extra' bucket: real per-inning samples get sparse
### past inning 9, and the batting-order mechanics don't meaningfully change
### between inning 10 and inning 13 -- both are "sudden-death, could end any
### half-inning" states.
###
### For a real historical PA at state (inning, half, outs_before), the target
### quantity is: for each slot X, how many MORE times does slot X bat for the
### REST OF THIS GAME (from right now through the actual end, whether that's a
### clean 9th, a walk-off, or extras)? This is computed directly by counting,
### for each PA row, how many LATER PA rows in the same (game_id, half)
### sequence share each slot value -- a reverse cumulative count.
build_remaining_pa_one_season <- function(season) {
  moments <- read_csv(file.path(data_dir, glue('pbp_moments_{season}.csv')), show_col_types = FALSE,
                       col_types = cols('game_date' = col_character(), .default = col_guess()))
  events <- read_csv(file.path(data_dir, glue('pbp_events_{season}.csv')), show_col_types = FALSE,
                      col_types = cols('game_date' = col_character(), .default = col_guess()))

  ## outs recorded AT each moment (any kind -- an out can occur on an 'action'
  ## moment too, e.g. a caught-stealing between at-bats), summed regardless of
  ## which player/role is credited -- only the COUNT matters here.
  outs_by_moment <-
    events %>% filter(stat == 'outs') %>% group_by(game_id, moment_id) %>%
    summarise('outs_this' = sum(n), .groups = 'drop')

  pa_seq <-
    moments %>%
    filter(kind %in% c('at_bat', 'action')) %>%
    left_join(outs_by_moment, by = c('game_id', 'moment_id')) %>%
    mutate('outs_this' = replace_na(outs_this, 0)) %>%
    arrange(game_id, inning, half, end_time) %>%
    group_by(game_id, inning, half) %>%
    mutate('outs_before' = lag(cumsum(outs_this), default = 0)) %>%
    ungroup() %>%
    filter(kind == 'at_bat', !is.na(batter_id), outs_before <= 2) %>%
    arrange(game_id, half, end_time) %>%
    group_by(game_id, half) %>%
    mutate('pa_rank' = row_number(), 'slot' = ((pa_rank - 1) %% 9) + 1) %>%
    ungroup() %>%
    mutate('inning_bucket' = pmin(inning, 10)) %>%  ## 10 = "10th or later"
    select(game_id, half, pa_rank, inning_bucket, outs_before, slot)

  ## For each historical PA row (a real observed game state), compute the
  ## remaining-PA count for EVERY target slot 1-9 -- not just the slot of
  ## whoever happens to be up at that row. This matters: a rostered batter
  ## being asked about could be in any slot relative to whoever the pbp
  ## happens to show at bat at a given historical instance of this state, so
  ## the state->slot table must marginalize over all 9 slots at every row, not
  ## just the "current" one. (An earlier draft only kept the current row's own
  ## slot via diagonal matrix indexing -- wrong: it would have answered "how
  ## many more times does the CURRENT batter come up" but not "how many more
  ## times does slot 6 come up" when slot 2 is the one actually at bat.)
  ##
  ## For a fixed slot indicator vector v (TRUE where slot==X, ordered by
  ## pa_rank), the inclusive from-here-to-end count at each position is
  ## rev(cumsum(rev(v))) -- fully vectorized per (game_id, half) group, no
  ## nested per-row loop (an earlier draft used one and was O(n^2) per group,
  ## far too slow at ~180k PAs/season).
  remaining_long <-
    pa_seq %>%
    arrange(game_id, half, pa_rank) %>%
    group_by(game_id, half) %>%
    group_modify(~{
      df <- .x
      remaining_mat <- sapply(1:9, function(s) rev(cumsum(rev(as.integer(df$slot == s)))))
      colnames(remaining_mat) <- paste0('slot_', 1:9)
      bind_cols(df, as_tibble(remaining_mat))
    }) %>%
    ungroup() %>%
    pivot_longer(starts_with('slot_'), names_to = 'target_slot', names_prefix = 'slot_',
                 values_to = 'remaining') %>%
    mutate('target_slot' = as.integer(target_slot))

  ## Aggregate WITHIN the season immediately rather than returning the full
  ## 9x-expanded row-level table (~1.6M rows/season) -- keeps peak memory to
  ## one season at a time; seasons are combined via a weighted mean below.
  remaining_long %>%
    group_by(inning_bucket, half, outs_before, target_slot) %>%
    summarise('n' = n(), 'mean_remaining' = mean(remaining), .groups = 'drop') %>%
    mutate('season' = season)
}

remaining_pa_by_season <- map_dfr(seasons, build_remaining_pa_one_season)

## combine seasons with an n-weighted mean (not a simple average of season
## means -- seasons don't all have equal sample sizes at every state, and
## sparser states/seasons shouldn't count as much as well-sampled ones).
## NOTE: within a single summarise() call, dplyr evaluates expressions
## sequentially and a newly-created name shadows the original column for
## LATER expressions in that same call. An earlier version wrote
## `summarise('n' = sum(n), 'x' = sum(mean_remaining * n) / sum(n))` -- the
## first expression's new scalar `n` (the total) then shadowed the original
## per-row `n` for the second expression, silently collapsing the weighted
## average into an unweighted sum(mean_remaining) across seasons (~4x too
## high with 4 seasons of similar-sized samples -- caught via a user
## sanity-check: ~4.2 expected remaining PAs for a leadoff hitter at the very
## start of a game, not the ~16.9 that bug produced). Fixed by using DISTINCT
## output names inside summarise(), then deriving the final columns in a
## separate mutate() afterward.
remaining_pa_table <-
  remaining_pa_by_season %>%
  group_by(inning_bucket, half, outs_before, target_slot) %>%
  summarise('total_n' = sum(n), 'weighted_sum' = sum(mean_remaining * n), .groups = 'drop') %>%
  mutate('n' = total_n, 'expected_remaining_pa' = weighted_sum / total_n) %>%
  select(inning_bucket, half, outs_before, target_slot, n, expected_remaining_pa) %>%
  arrange(half, inning_bucket, outs_before, target_slot)

write_csv(remaining_pa_table, file.path(data_dir, 'remaining_pa_table.csv'))

message(glue('remaining-PA table: {nrow(remaining_pa_table)} (inning_bucket x half x outs x slot) states, ',
             '{sum(remaining_pa_table$n)} total observations across seasons {paste(seasons, collapse = \", \")}'))
message('sanity check -- expected remaining PAs for slot 1, bottom half, 0 outs, by inning:')
print(remaining_pa_table %>% filter(target_slot == 1, half == 'bottom', outs_before == 0) %>%
        select(inning_bucket, n, expected_remaining_pa))

### --- (b) rest-of-start sampler -------------------------------------------------
### For an in-progress STARTER, how many more BASE points (outs, hits
### allowed, ER, BB, HBP, K, WP, balk, pickoff -- everything EXCEPT the QS/
### CG/SHO bonuses, which are Stage 3's job via pitcher_ev.R) will the rest of
### this start produce, conditioned on live state? Same roster-population
### filter as Component 2 (`roster_pop$starts` -- the rostered-quality SP
### pool, not full MLB), same reasoning: a rostered starter's rest-of-start
### production is systematically better than replacement-level.
###
### Conditioned on `outs_bucket` (floor(outs_so_far / 3) * 3, i.e. whole
### innings completed) only, not the full (outs, pitch_count, base_state)
### grid the plan originally sketched -- pitch_count and outs are highly
### correlated (both track "how far into the start"), and a 3-way grid gets
### sparse fast once split by season. A known, deliberate simplification,
### same spirit as Component 2's role-bucketed (not fully player-specific)
### distributions -- revisit with a finer grid if downstream calibration
### shows this is too coarse.
###
### Cross-pitcher moment_id attribution: outs/points at a moment must be
### grouped by (game_id, moment_id, mlbam_id), not moment_id alone -- a
### pitching change coinciding with a scoring play can otherwise mis-attribute
### stats across two different pitchers (documented at length in Stage 3's
### build_starter_state_stream.R -- same fix applied here).
build_rest_of_start_one_season <- function(season) {
  moments <- read_csv(file.path(data_dir, glue('pbp_moments_{season}.csv')), show_col_types = FALSE,
                       col_types = cols('game_date' = col_character(), .default = col_guess()))
  events <- read_csv(file.path(data_dir, glue('pbp_events_{season}.csv')), show_col_types = FALSE,
                      col_types = cols('game_date' = col_character(), .default = col_guess()))
  pitchers <- read_csv(file.path(data_dir, glue('pbp_pitchers_{season}.csv')), show_col_types = FALSE,
                        col_types = cols('game_date' = col_character(), .default = col_guess()))

  starter_games <-
    pitchers %>% filter(mlb_gs == 1) %>% select(game_id, mlbam_id, game_date) %>%
    inner_join(roster_pop[[as.character(season)]]$starts, by = c('mlbam_id', 'game_date'))

  pts_by_moment <-
    events %>% filter(role == 'pit') %>% inner_join(pit_weights, by = 'stat') %>%
    mutate('pts' = n * points) %>%
    group_by(game_id, moment_id, mlbam_id) %>% summarise('pts_this' = sum(pts), .groups = 'drop')
  outs_by_moment <-
    events %>% filter(role == 'pit', stat == 'outs') %>%
    group_by(game_id, moment_id, mlbam_id) %>% summarise('outs_this' = sum(n), .groups = 'drop')

  stream <-
    moments %>%
    filter(kind %in% c('at_bat', 'action'), !is.na(pitcher_id)) %>%
    inner_join(starter_games, by = c('game_id', 'pitcher_id' = 'mlbam_id')) %>%
    left_join(pts_by_moment, by = c('game_id', 'moment_id', 'pitcher_id' = 'mlbam_id')) %>%
    left_join(outs_by_moment, by = c('game_id', 'moment_id', 'pitcher_id' = 'mlbam_id')) %>%
    mutate('pts_this' = replace_na(pts_this, 0), 'outs_this' = replace_na(outs_this, 0)) %>%
    arrange(game_id, pitcher_id, moment_id) %>%
    group_by(game_id, pitcher_id) %>%
    mutate('pts_so_far' = cumsum(pts_this), 'outs_so_far' = cumsum(outs_this)) %>%
    ungroup() %>%
    mutate('outs_bucket' = floor(outs_so_far / 3) * 3)

  final_pts <-
    stream %>% group_by(game_id, pitcher_id) %>%
    summarise('final_pts' = max(pts_so_far), .groups = 'drop')

  stream %>%
    left_join(final_pts, by = c('game_id', 'pitcher_id')) %>%
    mutate('remaining' = final_pts - pts_so_far) %>%
    group_by(outs_bucket) %>%
    summarise('n' = n(), 'mean_remaining' = mean(remaining), 'var_remaining' = var(remaining),
              .groups = 'drop') %>%
    mutate('season' = season)
}

rest_of_start_by_season <- map_dfr(seasons, build_rest_of_start_one_season)

## combine seasons with an n-weighted mean/variance (distinct output names in
## the summarise() call, per the shadowing lesson learned in part (a) above)
rest_of_start_table <-
  rest_of_start_by_season %>%
  group_by(outs_bucket) %>%
  summarise('total_n' = sum(n), 'weighted_mean_sum' = sum(mean_remaining * n),
            'weighted_var_sum' = sum(var_remaining * n), .groups = 'drop') %>%
  mutate('n' = total_n, 'mean_remaining_base_pts' = weighted_mean_sum / total_n,
         'var_remaining_base_pts' = weighted_var_sum / total_n) %>%
  select(outs_bucket, n, mean_remaining_base_pts, var_remaining_base_pts) %>%
  arrange(outs_bucket)

write_csv(rest_of_start_table, file.path(data_dir, 'rest_of_start_table.csv'))

message(glue('\nrest-of-start table: {nrow(rest_of_start_table)} outs-bucket states, ',
             '{sum(rest_of_start_table$n)} total observations'))
message('sanity check -- expected remaining base points by outs completed so far:')
print(rest_of_start_table %>% mutate(across(where(is.numeric), ~round(.x, 3))))

### --- (c) future-games-per-team lookup -------------------------------------------
### For games a rostered player hasn't started yet this week: how many more
### will their real MLB team play in the matchup's remaining date range?
### Per-team, from the matchup date range (days their team actually plays,
### from real pbp game dates) -- each counted as a full expected game (the
### coarser of the three remaining-opportunity pieces; player-level precision
### lives in (a)/(b) above, not here).
###
### `team_schedule`: every (season, team, game_date, game_id) the team
### actually played, derived from pbp_pitchers -- every game has exactly 2
### participating teams (each contributing at least one pitcher row), so this
### is a complete team-level schedule with NO separate schedule source needed.
### Doubleheaders show as 2 distinct game_id rows on the same date, correctly
### counted as 2 games, not 1.
###
### `batter_team_by_game`: pbp_moments has no batter-team field (only
### pitcher_id). A batter's team for a given at-bat = the game's OTHER team,
### relative to whichever team his opposing pitcher (pitcher_id on that same
### moment) belongs to -- every game has exactly 2 teams, so "not the
### pitcher's team" uniquely identifies the batting team.
###
### Note: pooled ACROSS seasons, team codes show 31 distinct values, not 30 --
### not a bug. Each individual season correctly has exactly 30 (confirmed
### directly). The Athletics rebranded from OAK (2023-2024) to ATH
### (2025-2026, the Sacramento relocation), so the same franchise appears
### under two different codes across the season range. team_schedule is
### always used scoped to one season at a time downstream, so this never
### actually collides two different teams' schedules.
build_team_schedule_one_season <- function(season) {
  pitchers <- read_csv(file.path(data_dir, glue('pbp_pitchers_{season}.csv')), show_col_types = FALSE,
                        col_types = cols('game_date' = col_character(), .default = col_guess()))
  pitchers %>% distinct(game_id, game_date, team) %>% mutate('season' = season)
}

team_schedule <- map_dfr(seasons, build_team_schedule_one_season)
write_csv(team_schedule, file.path(data_dir, 'team_schedule.csv'))

build_batter_team_one_season <- function(season) {
  moments <- read_csv(file.path(data_dir, glue('pbp_moments_{season}.csv')), show_col_types = FALSE,
                       col_types = cols('game_date' = col_character(), .default = col_guess()))
  pitchers <- read_csv(file.path(data_dir, glue('pbp_pitchers_{season}.csv')), show_col_types = FALSE,
                        col_types = cols('game_date' = col_character(), .default = col_guess()))

  pitcher_team <- pitchers %>% distinct(game_id, 'pitcher_id' = mlbam_id, 'pitcher_team' = team)
  game_teams <- pitchers %>% distinct(game_id, team)

  moments %>%
    filter(kind == 'at_bat', !is.na(batter_id), !is.na(pitcher_id)) %>%
    distinct(game_id, game_date, 'mlbam_id' = batter_id, pitcher_id) %>%
    inner_join(pitcher_team, by = c('game_id', 'pitcher_id')) %>%
    inner_join(game_teams, by = 'game_id', relationship = 'many-to-many') %>%
    filter(team != pitcher_team) %>%
    distinct(game_id, game_date, mlbam_id, 'team' = team) %>%
    mutate('season' = season)
}

batter_team_by_game <- map_dfr(seasons, build_batter_team_one_season)
write_csv(batter_team_by_game, file.path(data_dir, 'batter_team_by_game.csv'))

message(glue('\nteam schedule: {nrow(team_schedule)} team-game rows across ',
             '{n_distinct(team_schedule$team)} teams, seasons {paste(seasons, collapse = \", \")}'))
message(glue('batter-team-by-game: {nrow(batter_team_by_game)} rows, ',
             '{n_distinct(batter_team_by_game$mlbam_id)} distinct batters'))
message('sanity check -- games played per team in a sample season (should cluster near 162, or fewer for a partial season):')
print(team_schedule %>% filter(season == 2025) %>% count(team) %>% summarise('min' = min(n), 'median' = median(n), 'max' = max(n)))

### --- (d) remaining RP appearances -----------------------------------------------
### "RP future appearances projected from each reliever's usage rate" (plan
### wording) -- deliberately NOT a fill-to-cap model like the SP side (3a).
### There IS a documented RP-appearance cap in scoring_rules.csv ("RP
### appearances > 5 per matchup"), but data/red_flags/rp_penalties.csv (the
### manually-curated ledger for it) has ambiguous semantics on inspection --
### rows show n_rp=4 (under the stated cap of 5) still carrying a penalty, and
### n_rp=6/7 with penalties that don't obviously scale like the SP boundary-
### day case did. Applying that penalty mechanism is explicitly deferred (the
### user chose to leave rp_penalties.csv unwired earlier this session, and
### build_timeline.R has never read it for any season). So this piece is
### instead a simple empirical PER-RELIEVER appearance RATE, not a cap-aware
### projection: for each rostered reliever, what fraction of his rostered-as-
### pitcher days did he actually appear in relief? Projected remaining
### appearances = days_left_in_matchup * that rate, with shrinkage toward the
### league-wide relief rate for thin per-player samples (same spirit as
### Component 2's batting shrinkage).
###
### Uses roster_pop$relief_slot (the TRUE RP roster slot, lineup_id==15), NOT
### roster_pop$relief (any pitcher slot, which Component 2 uses for a
### different purpose -- see roster_population.R). Using the broad `relief`
### population here was a real bug, caught via a user gut-check ("1 in 10
### games seems very sparse for the average RP"): it silently mixed in
### SP-slot rostered days (lineup_id==14, ~66% of that population), which
### have a near-0 relief-appearance rate by definition, dragging the
### league-wide average down to 0.118 when the true RP-slot rate is ~0.35 (one
### appearance roughly every 3 days) -- confirmed against a real player
### (Raisel Iglesias, a real closer) whose TRUE rate is close to that, not the
### diluted figure.
build_rp_rate_one_season <- function(season) {
  pitchers <- read_csv(file.path(data_dir, glue('pbp_pitchers_{season}.csv')), show_col_types = FALSE,
                        col_types = cols('game_date' = col_character(), .default = col_guess()))
  pop <- roster_pop[[as.character(season)]]$relief_slot

  relief_appearances <-
    pitchers %>% filter(mlb_gs == 0) %>% distinct(mlbam_id, game_date) %>%
    inner_join(pop, by = c('mlbam_id', 'game_date')) %>%
    mutate('appeared' = TRUE)

  pop %>%
    left_join(relief_appearances, by = c('mlbam_id', 'game_date')) %>%
    mutate('appeared' = replace_na(appeared, FALSE)) %>%
    group_by(mlbam_id) %>%
    summarise('rostered_days' = n(), 'appearances' = sum(appeared), .groups = 'drop') %>%
    mutate('season' = season)
}

rp_rate_by_season <- map_dfr(seasons, build_rp_rate_one_season)

## combine seasons by summing counts first (not averaging season rates), then
## deriving the rate -- avoids the same shadowing trap fixed in part (a)
rp_rate_totals <-
  rp_rate_by_season %>%
  group_by(mlbam_id) %>%
  summarise('rostered_days' = sum(rostered_days), 'appearances' = sum(appearances), .groups = 'drop')

league_rate <- sum(rp_rate_totals$appearances) / sum(rp_rate_totals$rostered_days)
shrinkage_k_rp <- 20  ## ~3 weeks of rostered-pitcher days

rp_rate_table <-
  rp_rate_totals %>%
  mutate('player_rate' = appearances / rostered_days,
         'shrink_w' = rostered_days / (rostered_days + shrinkage_k_rp),
         'shrunk_rate' = shrink_w * player_rate + (1 - shrink_w) * league_rate)

write_csv(rp_rate_table, file.path(data_dir, 'rp_appearance_rate.csv'))

message(glue('\nRP appearance rate: {nrow(rp_rate_table)} relievers, league-wide rate = ',
             '{round(league_rate, 3)} appearances/rostered-day'))
## NOTE: `rostered_days` counts ANY rostered-as-pitcher day (roster_pop$relief
## is deliberately broad -- any pitcher lineup slot, shared with Component
## 2's RP population definition), so sorting by rostered_days alone can surface
## a heavily-rostered STARTER who's rarely if ever used in relief (correctly
## near-0 appearances -- not a bug, just a poor example of a "workhorse").
## Sort by APPEARANCES instead to show a genuine high-usage reliever.
message('sanity check -- a genuine high-usage reliever (most real relief appearances) vs a thin-sample one:')
print(rp_rate_table %>% arrange(desc(appearances)) %>% slice(1) %>%
        mutate(across(where(is.numeric), ~round(.x, 3))))
print(rp_rate_table %>% filter(rostered_days <= 5) %>% slice(1) %>%
        mutate(across(where(is.numeric), ~round(.x, 3))))
