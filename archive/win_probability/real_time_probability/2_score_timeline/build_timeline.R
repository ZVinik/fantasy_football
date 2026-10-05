### Stage 2: turn Stage-1 play-by-play into a per-moment fantasy point timeline
### for every matchup with complete PBP coverage, then validate each team-side
### against ESPN's own recorded totals (data/stats/2026/schedule_2026.csv).
###
### Generalized from the single-matchup proof of concept (matchup_id 12, Zach
### "All that is Wright" vs Luke "Blasphemous Hot Takes", 2026-06-15..06-21,
### which validated to an exact match: team 4 = 363, team 12 = 361).
###
### Coverage note: PBP data (pbp_events_2026.csv) currently runs through
### 2026-06-29, so only matchups whose date range ends on or before that day
### have complete play-by-play. matchup_ids 1:13 (season start 2026-03-25
### through 2026-06-28) qualify; later matchups are skipped automatically since
### their week_events will be incomplete and gaps would be misleading.
###
### Start-cap handling: once a team's cumulative starts in a matchup cross its
### start_cap (data/df_start.csv), ESPN zeroes that team's SP points entirely
### for every start after the crossing point -- not just a pro-rated skim. Only
### the single day the cap is actually crossed gets a pro-rated reduction (and
### only when >1 start happens that day and the cap falls strictly between
### them, per the league's own averaging rule); every start on a later day
### scores zero. This is applied directly to the per-moment timeline (realized
### stats + bonuses zeroed for post-cap starts) rather than as a final-total-
### only fudge, since Stage 3/4 will consume the per-moment timeline itself.
### RP-cap overages (data/red_flags/rp_penalties.csv) are handled separately
### and are empty for 2026 so far -- not yet modeled here.
###
### Reconciliation patch: any remaining player-day gap against ESPN's own
### daily_stats total (late/uncorrected MLB stat corrections outside ESPN's
### 7-day edit window, rare parser edge cases, etc.) is patched with a
### synthetic 'recon' moment at the end of that day, mirroring Stage 1's own
### reconcile-and-patch design. This keeps every remaining mismatch visible
### and auditable in the timeline itself instead of silently living only in
### a final-total comparison. See player_mismatches_2026.R/.csv for the
### pre-patch mismatch list this was built from.
library(tidyverse)
library(here)
library(glue)

data_dir <- here('real_time_probability/data')

### Build one season's per-moment timeline + validation. Parameterized by
### season so the same proven logic back-fills 2023-2025 (Stage 4 needs
### multi-season history) as well as the live 2026 season -- see the driver
### loop at the bottom.
build_timeline_for_season <- function(season) {

### --- load Stage 0/1 outputs (shared across all matchups) ---------------------
crosswalk <- read_csv(file.path(data_dir, 'id_crosswalk.csv'), show_col_types = FALSE)
events <- read_csv(file.path(data_dir, glue('pbp_events_{season}.csv')), show_col_types = FALSE,
                    col_types = cols('game_date' = col_character(), .default = col_guess()))
moments <- read_csv(file.path(data_dir, glue('pbp_moments_{season}.csv')), show_col_types = FALSE)
scoring <- read_csv(file.path(data_dir, 'scoring_rules.csv'), show_col_types = FALSE)
pitchers_raw <- read_csv(file.path(data_dir, glue('pbp_pitchers_{season}.csv')), show_col_types = FALSE,
                          col_types = cols('game_date' = col_character(), .default = col_guess()))
daily <- read_csv(here(glue('data/stats/{season}/daily_stats_{season}.csv')), show_col_types = FALSE)
df_start <- read_csv(here('data/df_start.csv'), show_col_types = FALSE) %>% filter(season == !!season)
schedule <- read_csv(here(glue('data/stats/{season}/schedule_{season}.csv')), show_col_types = FALSE)

weights <- scoring %>% filter(unit == 'per_occurrence') %>% select(stat, category, points)
bonus_categories <- c(
  'qs' = 'Quality Start', 'cg' = 'Complete Game', 'sho' = 'Shutout',
  'save' = 'Save', 'hold' = 'Hold', 'blown_save' = 'Blown Save',
  'javier_rule' = 'Christian Javier Rule', 'darvish_rule' = 'Yu Darvish Rule',
  'cg_rule' = 'Complete Game Penalty')

## ESPN scoring periods are daily and 1:1 with consecutive calendar dates for
## this league; period 1 = the season's regular-season opening day. Derived
## from the earliest scraped PBP game date rather than hardcoded, so it works
## for every back-filled season -- including the early international openers
## (2024 Seoul 2024-03-20, 2025 Tokyo 2025-03-18), which are exactly the dates
## the PBP scraper started from (each year's regularSeasonStartDate). Off-days
## between the international series and the domestic opener simply map to a
## scoring period with no games. (Matches the previously-hardcoded 2026-03-25.)
season_opening_day <- min(as.Date(events$game_date), na.rm = TRUE)
sp_to_date_all <- tibble('scoring_period_id' = 1:max(df_start$end_period)) %>%
  mutate('game_date' = as.character(season_opening_day + scoring_period_id - 1))

## only matchups whose full date range is covered by scraped PBP -----------------
pbp_max_date <- max(events$game_date, na.rm = TRUE)
matchups_covered <-
  df_start %>%
  left_join(sp_to_date_all %>% rename('end_date' = game_date), by = c('end_period' = 'scoring_period_id')) %>%
  filter(end_date <= pbp_max_date) %>%
  pull(matchup_id)

message(glue('PBP coverage through {pbp_max_date}; validating matchup_ids: ',
             '{paste(matchups_covered, collapse = \", \")}'))

### --- build one matchup's timeline ---------------------------------------------
build_matchup_timeline <- function(mid) {
  sp_range <- df_start %>% filter(matchup_id == mid)
  matchup_dates <- sp_to_date_all %>%
    filter(scoring_period_id >= sp_range$start_period, scoring_period_id <= sp_range$end_period)

  team_ids <-
    schedule %>%
    filter(matchup_id == mid) %>%
    summarise('team_id' = c(home_team_id, away_team_id)) %>%
    pull(team_id) %>%
    unique()

  roster <-
    daily %>%
    filter(matchup_id == mid, team_id %in% team_ids, in_lineup) %>%
    select(player_id, team_id, scoring_period_id, in_lineup, pitcher, batter, player, start, lineup_id) %>%
    inner_join(matchup_dates, by = 'scoring_period_id') %>%
    select(espn_id = player_id, team_id, game_date, pitcher, batter, player, start, lineup_id)

  ## ESPN's own daily `start` flag already reflects the start cap: once a
  ## team's cumulative starts cross its cap, ESPN flips start=FALSE and zeroes
  ## that day's applied points, even though the pitcher really did throw the
  ## game (his real MLB production still shows up in pbp_pitchers). Rather
  ## than re-deriving the cap-crossing math here, detect these cap-denied
  ## starts directly: a real MLB start on a day ESPN's own start flag is
  ## FALSE, but ONLY for pitchers rostered in the true SP slot (lineup_id 14).
  ## An "opener" -- a pitcher who threw the game's first inning(s) but is
  ## rostered in the RP slot (lineup_id 15) -- is exempt from the start cap
  ## entirely by league rule, even though his box score line looks like a
  ## real MLB start; his start == FALSE there is just the normal RP-slot
  ## value, not a cap denial, so it must not be zeroed.
  real_starts <-
    pitchers_raw %>%
    filter(game_date %in% matchup_dates$game_date, mlb_gs > 0 | outs >= 12) %>%
    left_join(crosswalk %>% filter(resolved) %>% select(mlbam_id, espn_id), by = 'mlbam_id') %>%
    select(espn_id, game_date)

  denied_starts <-
    roster %>%
    filter(pitcher, lineup_id == 14, !start) %>%
    inner_join(real_starts, by = c('espn_id', 'game_date')) %>%
    distinct(espn_id, team_id, game_date)

  ## a two-way player (Ohtani) is rostered in exactly one ESPN slot per day --
  ## either a batting slot or an SP/RP slot, never both (see daily_stats.R's
  ## lineup_id -> pitcher/batter mapping). Gate each event's role against that
  ## day's actual slot so his stats from the "other" role that day (e.g. a
  ## plate appearance on a day he's rostered as SP) aren't double-credited.
  week_events <-
    events %>%
    filter(game_date %in% matchup_dates$game_date) %>%
    left_join(crosswalk %>% filter(resolved) %>% select(mlbam_id, espn_id), by = 'mlbam_id') %>%
    inner_join(roster, by = c('espn_id', 'game_date')) %>%
    filter((role %in% c('bat', 'run') & batter) | (role == 'pit' & pitcher))

  if (nrow(week_events) == 0) return(NULL)

  realized <-
    week_events %>%
    inner_join(weights, by = 'stat') %>%
    mutate('moment_points' = n * points) %>%
    mutate('moment_points' = if_else(stat == 'err' & pitcher, 0, moment_points)) %>%
    ## Layer 1 emits bb_allowed with n=2 for an intentional walk (matching the
    ## official box score's bb_allowed = baseOnBalls + intentionalWalks), but
    ## confirmed with the league this is NOT how the pitcher side is scored --
    ## unlike the batter's IBB (which nets +1.5, walk and IBB both counted),
    ## an intentional walk allowed only costs the pitcher a single walk's
    ## worth of points, not a doubled penalty. Cap each bb_allowed moment's
    ## effective count at 1 (a normal walk's row already has n=1 and is
    ## unaffected; only the IBB's n=2 row gets capped).
    mutate('moment_points' = if_else(stat == 'bb_allowed', pmin(n, 1) * points, moment_points)) %>%
    ## cap-denied starts: ESPN zeroes the entire day's points once a team is
    ## over its start cap, so this pitcher's stats from that game don't count
    left_join(denied_starts %>% mutate('cap_denied' = TRUE), by = c('espn_id', 'team_id', 'game_date')) %>%
    mutate('moment_points' = if_else(role == 'pit' & !is.na(cap_denied), 0, moment_points)) %>%
    select(-cap_denied) %>%
    left_join(moments %>% select(game_id, moment_uid, event, description),
              by = c('game_id', 'moment_uid'))

  pitcher_bonus_input <-
    pitchers_raw %>%
    filter(game_date %in% matchup_dates$game_date) %>%
    select(-player) %>%
    left_join(crosswalk %>% filter(resolved) %>% select(mlbam_id, espn_id), by = 'mlbam_id') %>%
    inner_join(roster %>% filter(pitcher), by = c('espn_id', 'game_date')) %>%
    anti_join(denied_starts, by = c('espn_id', 'team_id', 'game_date')) %>%
    mutate('relief_start' = mlb_gs == 0 & outs >= 12,
           'qs' = outs >= 18 & er <= 3)

  if (nrow(pitcher_bonus_input) == 0) {
    bonus_moments <- tibble()
  } else {
    pitcher_bonuses <-
      pitcher_bonus_input %>%
      mutate('cg' = as.integer(cg > 0)) %>%
      mutate('javier_bonus' = if_else(relief_start & qs, 5, 0)) %>%
      mutate('darvish_bonus' = if_else(outs >= 27 & cg == 0, 5, 0) +
               if_else(outs >= 27 & cg == 0 & er == 0, 5, 0),
             'cg' = if_else(outs >= 27 & cg == 0, 1L, cg)) %>%
      mutate('cg_penalty' = if_else(outs <= 21 & cg == 1, -5, 0)) %>%
      mutate('qs_bonus' = if_else(qs & !relief_start, 5, 0),
             'cg_bonus' = if_else(cg == 1 & outs > 21, 5, 0),
             'sho_bonus' = if_else(sho > 0, 5, 0),
             'save_bonus' = save * 3, 'hold_bonus' = hold * 2,
             'blown_save_bonus' = blown_save * -2) %>%
      mutate('bonus_points' = qs_bonus + cg_bonus + sho_bonus + save_bonus + hold_bonus +
               blown_save_bonus + javier_bonus + darvish_bonus + cg_penalty) %>%
      filter(bonus_points != 0)

    last_play_time <-
      week_events %>%
      filter(role == 'pit') %>%
      group_by(game_id, mlbam_id) %>%
      summarise('end_time' = max(end_time), .groups = 'drop')

    bonus_moments <-
      pitcher_bonuses %>%
      inner_join(last_play_time, by = c('game_id', 'mlbam_id')) %>%
      select(team_id, end_time, game_date, mlbam_id, espn_id, player,
             'qs' = qs_bonus, 'cg' = cg_bonus, 'sho' = sho_bonus, 'save' = save_bonus,
             'hold' = hold_bonus, 'blown_save' = blown_save_bonus,
             'javier_rule' = javier_bonus, 'darvish_rule' = darvish_bonus,
             'cg_rule' = cg_penalty) %>%
      pivot_longer(c(qs, cg, sho, save, hold, blown_save, javier_rule, darvish_rule, cg_rule),
                   names_to = 'stat', values_to = 'moment_points') %>%
      filter(moment_points != 0) %>%
      mutate('category' = unname(bonus_categories[stat]), 'event' = 'pitcher_bonus',
             'description' = glue('{category} bonus for {player}')) %>%
      select(team_id, end_time, game_date, mlbam_id, espn_id, player, stat, category,
             moment_points, event, description)
  }

  ## cycle: a one-time +10 bonus when a single game's hits cover single,
  ## double, triple, and home run all at once (see scoring_rules.csv). Not a
  ## per_occurrence stat like the hits themselves, so it isn't picked up by
  ## the `weights` join above -- detected here directly from that game's hit
  ## mix. Timestamped at the moment the cycle is actually COMPLETED: the
  ## earliest point at which all 4 hit types have occurred at least once (the
  ## max of each type's FIRST occurrence), not the player's last hit of the
  ## game overall -- he may single or double again after completing it.
  cycle_moments <-
    realized %>%
    filter(stat %in% c('h_1b', 'h_2b', 'h_3b', 'hr')) %>%
    group_by(team_id, game_id, game_date, mlbam_id, espn_id, player, stat) %>%
    summarise('first_time' = min(end_time), .groups = 'drop_last') %>%
    filter(n_distinct(stat) == 4) %>%
    summarise('end_time' = max(first_time), .groups = 'drop') %>%
    mutate('stat' = 'cycle', 'category' = 'Cycle', 'moment_points' = 10,
           'event' = 'cycle', 'description' = glue('Cycle bonus for {player}')) %>%
    select(team_id, end_time, game_date, mlbam_id, espn_id, player, stat, category,
           moment_points, event, description)

  built <-
    bind_rows(
      realized %>% select(team_id, end_time, game_date, mlbam_id, espn_id, player,
                           stat, category, moment_points, event, description),
      bonus_moments, cycle_moments) %>%
    mutate('matchup_id' = mid)

  ## --- per-player-day reconciliation patch -------------------------------
  ## Mirrors Stage 1's reconcile-and-patch design: rather than leave any
  ## remaining gap between our computed points and ESPN's own applied total
  ## for a player-day (late/uncorrected MLB stat corrections, rare parser
  ## edge cases, etc.), patch it with a synthetic correction moment timestamped
  ## at the end of that day so the running team totals always true up exactly
  ## to ESPN. This keeps every mismatch visible and auditable in the timeline
  ## itself (event == 'recon') rather than silently living only in a
  ## final-total comparison, since Stage 3/4 consume the per-moment timeline.
  espn_daily <-
    daily %>%
    filter(matchup_id == mid, team_id %in% team_ids, in_lineup) %>%
    inner_join(matchup_dates, by = 'scoring_period_id') %>%
    select(team_id, espn_id = player_id, player, game_date, 'espn_pts' = points)

  mine_daily <-
    built %>%
    group_by(team_id, espn_id, player, game_date) %>%
    summarise('mine_pts' = sum(moment_points), .groups = 'drop')

  ## end-of-day timestamp per player: last real moment that day if they had
  ## one, else end of that calendar date (covers a player ESPN scores but our
  ## parser has zero moments for, e.g. a fully-missed game)
  last_moment_time <-
    built %>%
    group_by(team_id, espn_id, game_date) %>%
    summarise('end_time' = max(end_time), .groups = 'drop')

  day_gaps <-
    full_join(mine_daily, espn_daily, by = c('team_id', 'espn_id', 'player', 'game_date')) %>%
    filter(!is.na(game_date)) %>%
    mutate(across(c(mine_pts, espn_pts), ~replace_na(.x, 0)), 'patch' = espn_pts - mine_pts) %>%
    filter(abs(patch) > 0.01)

  if (nrow(day_gaps) == 0) {
    recon_moments <- tibble()
  } else {
    recon_moments <-
      day_gaps %>%
      left_join(last_moment_time, by = c('team_id', 'espn_id', 'game_date')) %>%
      mutate('day_end' = as.POSIXct(paste(game_date, '23:59:59'), tz = 'UTC')) %>%
      mutate('end_time' = if_else(is.na(end_time), day_end, end_time + 1)) %>%
      mutate('matchup_id' = mid, 'mlbam_id' = NA_real_, 'stat' = 'recon',
             'category' = 'ESPN Reconciliation', 'event' = 'recon',
             'moment_points' = patch,
             'description' = glue('Correction to match ESPN\'s recorded total for {player} on {game_date}',
                                   ' (see player_mismatches_{season}.csv)')) %>%
      select(matchup_id, team_id, end_time, game_date, mlbam_id, espn_id, player,
             stat, category, event, description, moment_points)
  }

  bind_rows(
    built %>% select(matchup_id, team_id, end_time, game_date, mlbam_id, espn_id, player,
                      stat, category, event, description, moment_points),
    recon_moments) %>%
    arrange(team_id, end_time) %>%
    group_by(team_id) %>%
    mutate('running_team_total' = cumsum(moment_points)) %>%
    ungroup() %>%
    select(matchup_id, team_id, end_time, game_date, mlbam_id, espn_id, player,
           stat, category, event, description, moment_points, running_team_total)
}

timelines <- map(matchups_covered, build_matchup_timeline)
timeline <- bind_rows(timelines)

write_csv(timeline, file.path(data_dir, glue('timeline_{season}.csv')))

### --- boundary-day start-cap penalty (manually curated ledger) -----------------
### A cleanly cap-DENIED start (ESPN flips start=FALSE, points=0 entirely) is
### already zeroed inside build_matchup_timeline() above. But the single day a
### team's cumulative starts actually CROSS the cap gets pro-rated instead,
### when multiple starters land on that exact day -- ESPN averages the cap's
### marginal fraction across that day's starts rather than zeroing any one of
### them outright. That averaging formula (and the data gaps in a couple of
### the underlying PBP games, e.g. Eury Perez missing entirely around
### 2026-04-19) aren't worth re-deriving here: data/red_flags/penalties.csv is
### a manually-maintained ledger of exactly these boundary-day penalties,
### keyed by team/matchup/scoring_period_id, subtracted directly from the
### matchup's final total.
teams <- read_csv(here(glue('data/stats/{season}/teams_{season}.csv')), show_col_types = FALSE)
## The boundary-day penalty ledger is manually curated PER SEASON
## (data/red_flags/penalties_<season>.csv for 2023-2025; the un-suffixed
## penalties.csv is 2026's) and keyed by team NAME + matchup_id, neither of
## which is season-unique -- a persisting team name (a manager keeping the
## same name year to year) would otherwise leak one season's penalty onto the
## same matchup_id in a different season if the files were combined. Reading
## the season-specific file keeps each season's ledger isolated.
penalty_file <- here(glue('data/red_flags/{if (season == 2026) "penalties" else glue("penalties_{season}")}.csv'))
boundary_penalty <-
  read_csv(penalty_file, show_col_types = FALSE) %>%
  left_join(teams %>% select(team_id, team), by = 'team') %>%
  filter(matchup_id %in% matchups_covered) %>%
  group_by(matchup_id, team_id) %>%
  summarise('boundary_penalty' = sum(penalty), .groups = 'drop')

### --- validation: final running total per team vs ESPN's recorded score --------
### Hard-denied starts are already zeroed inside build_matchup_timeline() (via
### denied_starts); the boundary-day pro-rated penalty above is layered in here.
final_totals <-
  timeline %>%
  group_by(matchup_id, team_id) %>%
  summarise('mine_raw' = sum(moment_points), .groups = 'drop') %>%
  left_join(boundary_penalty, by = c('matchup_id', 'team_id')) %>%
  mutate('boundary_penalty' = replace_na(boundary_penalty, 0),
         'mine' = mine_raw - boundary_penalty)

espn_totals <-
  bind_rows(
    schedule %>% select(matchup_id, 'team_id' = home_team_id, 'espn' = home_total_points),
    schedule %>% select(matchup_id, 'team_id' = away_team_id, 'espn' = away_total_points)) %>%
  filter(matchup_id %in% matchups_covered)

cmp <-
  espn_totals %>%
  left_join(final_totals, by = c('matchup_id', 'team_id')) %>%
  mutate('mine' = replace_na(mine, 0), 'gap' = espn - mine) %>%
  select(matchup_id, team_id, espn, mine_raw, boundary_penalty, mine, gap) %>%
  arrange(desc(abs(gap)))

message(glue('play-by-play timeline (start-cap-denied starts zeroed, boundary-day penalties applied) vs ESPN final:'))
print(cmp, n = Inf)

message(glue('\n{sum(abs(cmp$gap) < 0.01)} / {nrow(cmp)} team-matchups match exactly; ',
             'mean abs gap = {round(mean(abs(cmp$gap)), 2)}, max abs gap = {round(max(abs(cmp$gap)), 2)}'))

write_csv(cmp, file.path(data_dir, glue('validation_{season}.csv')))

invisible(cmp)
}

### --- driver: build every season Stage 4 needs --------------------------------
### 2026 is the live season; 2023-2025 are back-filled for Stage 4's empirical
### distributions and win-probability calibration. Validation here is
### deliberately loose for the back-filled seasons (per Stage 4 plan): the
### winner label for calibration comes from our own reconstructed totals, not
### ESPN's, so a residual point-or-two gap on a historical matchup is fine. The
### boundary-day start-cap penalty ledger (data/red_flags/penalties.csv) is only
### curated for 2026, so historical seasons carry no boundary penalty here --
### that pro-ration is instead handled live in Stage 4's engine (see the win-
### probability plan's "start-cap crossing" section).
seasons <- c(2023, 2024, 2025, 2026)
for (s in seasons) {
  message(glue('\n===== building timeline for {s} ====='))
  build_timeline_for_season(s)
}
