### Stage 4 Component 5: the win-probability engine itself. Walks a matchup's
### timeline (data/timeline_<season>.csv -- already scoring-event granularity,
### one row per fantasy-relevant play) in end_time order and, at each event,
### recomputes each team's win probability from
###   wp = Phi((realized_A + mu_A - realized_B - mu_B) / sqrt(sigma2_A + sigma2_B))
### where mu/sigma2 are the mean/variance of each team's REMAINING production
### this matchup, summed across every rostered player's independent
### contribution (the CLT design from the Stage 4 plan). See that plan's
### "The model" section for the full derivation.
###
### This file only ASSEMBLES the four already-built pieces -- it fits no new
### model and defines no new distribution:
###   - prod_dist_batting.csv / prod_dist_batting_slots.csv (Component 2): what
###     one more PA is worth
###   - remaining_pa_table.csv (Component 3a): how many more PAs are left in
###     an in-progress game, from live state
###   - rest_of_start_table.csv (Component 3b) + prod_dist_pitching.csv
###     (Component 2): base pitching points, in-progress and future
###   - rp_appearance_rate.csv (Component 3f): future relief-appearance rate
###   - team_schedule.csv / batter_team_by_game.csv (Component 3c): how many
###     future games are left for a player's real MLB team
###   - start_cap.R (Component 3e): fill-to-cap projection + reactive crossing
###   - pitcher_projection.R (Component 4): Stage 3 QS/CG/SHO/save/hold/
###     blown-save bonus EV, mean AND variance, live-state and future
###
### --- Live state reconstruction -------------------------------------------------
### The timeline itself carries no game state (outs/inning/pitch_count/base
### runners) -- it is a pure scoring-event stream. To project each ACTIVE
### player's remaining production at a given timeline event, this file derives
### "as-of this end_time, what is this player's live game state" directly from
### pbp_moments: for a batter or pitcher currently mid-game, the most recent
### pbp_moments row in that game at or before the event's end_time. This is
### computed ONCE per matchup as a per-game state stream (not a per-event
### lookup -- O(events) not O(events * players)), then joined to each timeline
### event by (game_id, end_time) via a rolling join.
###
### --- Player buckets at each moment ----------------------------------------------
### Every rostered player, at any instant, is in exactly one of:
###   (1) mid-game TODAY, still active -- live-state remaining production
###   (2) already played today (game over) or hasn't played today -- no
###       contribution from "today", only future-day production
###   (3) never plays again this matchup (past team's last scheduled date in
###       the matchup window) -- zero remaining contribution
### Future-day production (batters: PAs; SP: fill-to-cap starts; RP: rate x
### days-left) is counted from days STRICTLY AFTER today's game_date (or all
### remaining scheduled days, if the player has no game today at all) through
### the matchup's end_date -- see team_schedule.csv for which dates a
### player's real MLB team actually plays.
###
### --- Start-cap interaction -------------------------------------------------------
### 3a's two pieces enter here directly: (i) PROJECTED remaining starts fill
### only to `cap - starts_used_so_far` (never anticipates a crossing), each a
### full expected start; (ii) REALIZED crossing is applied reactively as SP
### starts begin in the live feed -- starts_used_so_far and starts_begun_today
### are tracked per team while walking the timeline, and crossing_fraction()
### rescales that day's SP realized+in-progress contribution the instant an
### over-cap start begins.
###
### Run: Rscript real_time_probability/4_win_prob/win_prob.R [season]
### Writes: data/win_prob_<season>.csv
suppressMessages(library(tidyverse))
library(here)
library(glue)

args <- commandArgs(trailingOnly = TRUE)
season <- if (length(args) >= 1) as.integer(args[1]) else 2025

data_dir <- here('real_time_probability/data')

source(here('real_time_probability/4_win_prob/roster_population.R'))
source(here('real_time_probability/4_win_prob/start_cap.R'))
source(here('real_time_probability/4_win_prob/pitcher_projection.R'))  ## also sources pitcher_ev.R

## base_state_from_runners() (pitcher_ev.R) is scalar (if/else on a single
## row); vectorize locally for use inside mutate() over a whole column.
base_state_from_runners_vec <- Vectorize(base_state_from_runners)

### --- load Stage 2-4 outputs (shared across every matchup this season) --------
timeline <- read_csv(file.path(data_dir, glue('timeline_{season}.csv')), show_col_types = FALSE,
                      col_types = cols('game_date' = col_character(), .default = col_guess()))
moments <- read_csv(file.path(data_dir, glue('pbp_moments_{season}.csv')), show_col_types = FALSE,
                     col_types = cols('game_date' = col_character(), .default = col_guess()))
pitchers_raw <- read_csv(file.path(data_dir, glue('pbp_pitchers_{season}.csv')), show_col_types = FALSE,
                          col_types = cols('game_date' = col_character(), .default = col_guess()))
daily <- read_csv(here(glue('data/stats/{season}/daily_stats_{season}.csv')), show_col_types = FALSE)
schedule_fantasy <- read_csv(here(glue('data/stats/{season}/schedule_{season}.csv')), show_col_types = FALSE)
df_start <- read_csv(here('data/df_start.csv'), show_col_types = FALSE) %>% filter(season == !!season)
crosswalk <- read_csv(file.path(data_dir, 'id_crosswalk.csv'), show_col_types = FALSE) %>%
  filter(resolved) %>% select(mlbam_id, espn_id)

prod_bat_player <- read_csv(file.path(data_dir, 'prod_dist_batting.csv'), show_col_types = FALSE)
prod_bat_slot <- read_csv(file.path(data_dir, 'prod_dist_batting_slots.csv'), show_col_types = FALSE)
remaining_pa <- read_csv(file.path(data_dir, 'remaining_pa_table.csv'), show_col_types = FALSE)
prod_pit <- read_csv(file.path(data_dir, 'prod_dist_pitching.csv'), show_col_types = FALSE)
rest_of_start <- read_csv(file.path(data_dir, 'rest_of_start_table.csv'), show_col_types = FALSE)
rp_rate <- read_csv(file.path(data_dir, 'rp_appearance_rate.csv'), show_col_types = FALSE)
batter_team_by_game <- read_csv(file.path(data_dir, 'batter_team_by_game.csv'), show_col_types = FALSE,
                                 col_types = cols('game_date' = col_character(), .default = col_guess())) %>%
  filter(season == !!season)

## season_opening_day: same derivation as build_timeline.R -- period 1 = the
## earliest scraped PBP game date, not a hardcoded date (covers early
## international-series openers). Used to convert df_start's start_period/
## end_period into real calendar dates for a matchup's true date range.
season_opening_day <- min(as.Date(timeline$game_date), na.rm = TRUE)

sp_mean_base <- prod_pit %>% filter(role_bucket == 'start') %>% pull(mean_base_pts)
sp_var_base <- prod_pit %>% filter(role_bucket == 'start') %>% pull(var_base_pts)
rp_mean_base <- prod_pit %>% filter(role_bucket == 'relief') %>% pull(mean_base_pts)
rp_var_base <- prod_pit %>% filter(role_bucket == 'relief') %>% pull(var_base_pts)
league_rp_rate <- sum(rp_rate$appearances) / sum(rp_rate$rostered_days)

## league-wide fallback for a slot-1 lead-off-style expected PA count, used
## only as a last resort if remaining_pa lookup somehow misses (should not
## happen for the fixed (1, 'top', 0) key used for a full future game, but
## guards a table sparsity edge case defensively)
FULL_GAME_PA_FALLBACK <- 4.3

## first pbp moment of a half-inning-sequence's game-start state, used to
## value a FULL future game's expected PAs for a given batting slot: how many
## times will slot X bat across an entire (average) game, from the very start.
full_game_expected_pa <- remaining_pa %>% filter(inning_bucket == 1, outs_before == 0) %>%
  group_by(target_slot) %>% summarise('expected_pa' = mean(expected_remaining_pa), .groups = 'drop')
full_game_pa_by_slot <- setNames(full_game_expected_pa$expected_pa, full_game_expected_pa$target_slot)

## --- fast keyed lookups (named vectors, O(1) per access) ------------------------
## The engine calls these once PER ACTIVE PLAYER PER TIMELINE EVENT -- tens of
## millions of times across 4 seasons -- so every hot-path lookup below is a
## pre-built named-vector/list index, never a dplyr::filter() inside the walk.
remaining_pa_key <- with(remaining_pa, paste(inning_bucket, half, outs_before, target_slot))
remaining_pa_by_key <- setNames(remaining_pa$expected_remaining_pa, remaining_pa_key)
## coarser (inning_bucket, half, target_slot) fallback mean, for an
## outs_before value the table's sample never observed at that state
remaining_pa_coarse <- remaining_pa %>% group_by(inning_bucket, half, target_slot) %>%
  summarise('m' = mean(expected_remaining_pa), .groups = 'drop')
remaining_pa_coarse_key <- with(remaining_pa_coarse, paste(inning_bucket, half, target_slot))
remaining_pa_coarse_by_key <- setNames(remaining_pa_coarse$m, remaining_pa_coarse_key)

rest_of_start_by_bucket <- rest_of_start %>% arrange(outs_bucket)
rest_of_start_mean_vec <- setNames(rest_of_start_by_bucket$mean_remaining_base_pts, rest_of_start_by_bucket$outs_bucket)
rest_of_start_var_vec <- setNames(rest_of_start_by_bucket$var_remaining_base_pts, rest_of_start_by_bucket$outs_bucket)
rest_of_start_max_bucket <- max(rest_of_start_by_bucket$outs_bucket)

rp_rate_by_player <- setNames(rp_rate$shrunk_rate, rp_rate$mlbam_id)

### --- per-game live-state stream (batters) --------------------------------------
### For every plate appearance across the season, the state AS OF that moment:
### slot, inning_bucket, half, outs_before -- exactly the remaining_pa_table
### key -- so a live lookup at any timeline event just matches this state to
### the table. Built once for the whole season (not per-matchup) since a
### matchup only ever touches a small date slice of it downstream via the
### timeline's own game_date filter.
build_batter_state_stream <- function() {
  events_local <- read_csv(file.path(data_dir, glue('pbp_events_{season}.csv')), show_col_types = FALSE,
                            col_types = cols('game_date' = col_character(), .default = col_guess()))
  outs_by_moment <- events_local %>% filter(stat == 'outs') %>% group_by(game_id, moment_id) %>%
    summarise('outs_this' = sum(n), .groups = 'drop')

  moments %>%
    filter(kind %in% c('at_bat', 'action'), !is.na(batter_id)) %>%
    left_join(outs_by_moment, by = c('game_id', 'moment_id')) %>%
    mutate('outs_this' = replace_na(outs_this, 0)) %>%
    arrange(game_id, inning, half, end_time) %>%
    group_by(game_id, inning, half) %>%
    ## outs_before as of THIS moment, within the current half-inning (resets
    ## each half -- mirrors build_remaining_opportunity.R part (a) exactly)
    mutate('outs_before' = lag(cumsum(outs_this), default = 0)) %>%
    ungroup() %>%
    arrange(game_id, half, end_time) %>%
    group_by(game_id, half) %>%
    mutate('pa_seq' = row_number(), 'slot' = ((pa_seq - 1) %% 9) + 1) %>%
    ungroup() %>%
    mutate('inning_bucket' = pmin(inning, 10)) %>%
    select(game_id, game_date, end_time, mlbam_id = batter_id, inning_bucket, half, outs_before, slot)
}
batter_state_stream <- build_batter_state_stream() %>% arrange(end_time)
## keyed by (mlbam_id, game_date), sorted by end_time so the LAST row per key
## is the state as-of the end of that player's day -- the engine takes the
## last row with end_time <= as_of_time via a per-(player, game_date) split,
## computed once here rather than filtered per call.
## NOTE: split(x, f) matches x[i] to f[i] BY POSITION -- x and the grouping
## vector must be derived from the SAME already-sorted frame, or rows land in
## the wrong (player, game_date) bucket. An earlier version computed the sort
## key from `batter_state_stream %>% arrange(end_time)` (the first arg) but
## the grouping vector from the original UNSORTED `batter_state_stream` (the
## second arg) -- silently misaligned every row. Caught via a user gut-check
## on the matchup-12 chart ("16% WP right before a nearly-decided game makes
## no sense"): the live-state lookup was returning PAs from unrelated games
## back in April/May instead of the actual live game, inflating remaining
## production for players whose real games had nearly ended.
batter_state_by_player_day <- split(batter_state_stream, with(batter_state_stream, paste(mlbam_id, game_date)))

### --- per-game live-state stream (pitchers) -------------------------------------
### outs/er/pitch_count/base_state as of each moment a pitcher is on the mound
### -- same state definition pitcher_ev.R's models were trained on. Earned
### runs accrue only while that specific pitcher is responsible; approximate
### here with the pitcher's own cumulative 'er' event count (already
### per-pitcher-attributed in pbp_events, mirroring build_starter_state_
### stream.R's own logic) rather than re-deriving inherited-runner
### responsibility from scratch.
build_pitcher_state_stream <- function() {
  events <- read_csv(file.path(data_dir, glue('pbp_events_{season}.csv')), show_col_types = FALSE,
                      col_types = cols('game_date' = col_character(), .default = col_guess()))
  er_by_moment <- events %>% filter(role == 'pit', stat == 'er') %>%
    group_by(game_id, moment_id, mlbam_id) %>% summarise('er_this' = sum(n), .groups = 'drop')
  outs_by_moment <- events %>% filter(role == 'pit', stat == 'outs') %>%
    group_by(game_id, moment_id, mlbam_id) %>% summarise('outs_this' = sum(n), .groups = 'drop')

  moments %>%
    filter(kind %in% c('at_bat', 'action'), !is.na(pitcher_id)) %>%
    left_join(er_by_moment, by = c('game_id', 'moment_id', 'pitcher_id' = 'mlbam_id')) %>%
    left_join(outs_by_moment, by = c('game_id', 'moment_id', 'pitcher_id' = 'mlbam_id')) %>%
    mutate('er_this' = replace_na(er_this, 0), 'outs_this' = replace_na(outs_this, 0)) %>%
    arrange(game_id, pitcher_id, end_time) %>%
    group_by(game_id, pitcher_id) %>%
    mutate('er_so_far' = cumsum(er_this), 'outs_so_far' = cumsum(outs_this),
           'outs_bucket' = floor(outs_so_far / 3) * 3) %>%
    ungroup() %>%
    mutate('base_state' = base_state_from_runners_vec(on_1b, on_2b, on_3b)) %>%
    select(game_id, game_date, end_time, mlbam_id = pitcher_id, outs_so_far, outs_bucket,
           er_so_far, pitch_count, base_state)
}
pitcher_state_stream <- build_pitcher_state_stream() %>% arrange(end_time)
## see batter_state_by_player_day's note above -- split()'s data and grouping
## vector must come from the SAME sorted frame or rows land in the wrong
## bucket; fixed the same way here.
pitcher_state_by_player_day <- split(pitcher_state_stream, with(pitcher_state_stream, paste(mlbam_id, game_date)))
## one row per (game_id, mlbam_id) relief appearance -- which game_id(s) a
## reliever pitched in on a given day, keyed for the entry-context lookup.
pitcher_game_by_player_day <- pitcher_state_stream %>% distinct(mlbam_id, game_date, game_id)

### entry context for relievers -- first live-state row of each relief
### appearance, needed as the fixed (entry_inning, entry_margin, entry_outs,
### entry_base_state) args to reliever_bonus_mean_var(). Margin = this
### pitcher's team's score minus the opponent's at his moment of entry;
### derived from home_score/away_score + which side he pitched (half=='top'
### means the pitcher's team is home).
build_reliever_entry_context <- function() {
  moments %>%
    filter(kind %in% c('at_bat', 'action'), !is.na(pitcher_id)) %>%
    arrange(game_id, pitcher_id, end_time) %>%
    group_by(game_id, pitcher_id) %>% slice(1) %>% ungroup() %>%
    mutate('pitcher_is_home' = half == 'top',
           'entry_margin' = if_else(pitcher_is_home, home_score - away_score, away_score - home_score),
           'entry_base_state' = base_state_from_runners_vec(on_1b, on_2b, on_3b),
           'entry_outs' = 0) %>%
    select(game_id, mlbam_id = pitcher_id, entry_inning = inning, entry_margin, entry_outs, entry_base_state)
}
reliever_entry_context <- build_reliever_entry_context()
## keyed by (game_id, mlbam_id) for O(1) lookup during the walk
reliever_entry_by_game_player <- setNames(
  split(reliever_entry_context, seq_len(nrow(reliever_entry_context))),
  with(reliever_entry_context, paste(game_id, mlbam_id)))

## last moment_id/end_time per (game_id, mlbam_id) pitching appearance, and
## per game overall, to know when a player's game is OVER (no more live
## contribution today) vs still in progress as of a given end_time.
pitcher_last_moment <- pitcher_state_stream %>% group_by(game_id, mlbam_id) %>%
  summarise('last_end_time' = max(end_time), .groups = 'drop')
game_last_moment <- moments %>% group_by(game_id) %>% summarise('game_end_time' = max(end_time), .groups = 'drop')

## --- per-GAME_ID start/end/home-away lookup ------------------------------------
## Keyed by game_id (one real MLB game), NOT (team, game_date) -- an earlier
## version collapsed all of a team's game_ids sharing a game_date into one
## start/end window via group_by(team, game_date) %>% summarise(min/max).
## That is wrong whenever a team's games don't cleanly map 1:1 to calendar
## dates: a SUSPENDED game resumed on a later date (confirmed directly: the
## Braves' 2026-06-16 game was suspended and completed on 06-17) has pbp rows
## whose game_date labels span two different days for what is really one
## continuous game_id, and a real doubleheader has two distinct game_ids
## sharing one game_date. Either case broke the (team, game_date)-keyed
## window: the engine would either think a game was "still active" long past
## when it actually ended, or flip between "active"/"not active" as events
## from the two real games interleaved -- producing a spurious ~80 point
## single-step swing that reversed a few seconds later on the matchup-12
## chart (caught via user pushback: "even a game ending shouldn't ever move
## points by 80 -- if we have to true up by that much, something's wrong").
## Fixed by keying strictly on game_id: each real game gets its own
## unambiguous start/end/home-away, and a team's active game as of a given
## timestamp is found by scanning ALL of that team's game_ids (not a single
## (team, game_date) slot) for one whose window contains as_of_time.
game_first_moment <- moments %>% group_by(game_id) %>% summarise('game_start_time' = min(end_time), .groups = 'drop')
## NOTE: distinct(game_id, team, game_date) can legitimately produce TWO rows
## for the same (game_id, team) when a suspended game's pbp rows carry two
## different game_date labels -- both rows correctly point at the SAME
## game_start_time/game_end_time below (joined by game_id alone), so this is
## intentional, not a duplication bug.
## floor game_start_time / ceiling game_end_time to whole seconds: pbp_
## moments' end_time carries sub-second precision, but timeline_<season>.csv
## (and therefore every as_of_time this file ever compares against) is
## truncated to whole seconds on its own CSV round-trip. Without this, a
## game's real first moment (e.g. 17:36:50.71) could be LATER than a
## timeline event at the same displayed second (17:36:50.00), making
## `game_start_time <= as_of_time` spuriously FALSE for that one event --
## the player is treated as not-yet-active for one extra event, THEN flips.
## Caught via a user-requested audit table showing an SP's credit going
## straight from a full future-start value to hard zero (not the smooth
## opening-state transition intended) exactly at his own game's start
## second. Flooring start / ceiling end errs toward calling a game "active"
## slightly early and "ended" slightly late -- the safe direction, since the
## alternative (a real in-progress player briefly falling through both the
## live-state AND future-game branches) is the actual failure mode here.
game_window <- pitchers_raw %>% distinct(game_id, team, game_date) %>%
  inner_join(game_first_moment %>% mutate('game_start_time' = floor_date(game_start_time, 'second')), by = 'game_id') %>%
  inner_join(game_last_moment %>% mutate('game_end_time' = ceiling_date(game_end_time, 'second')), by = 'game_id')
## home/away per (game_id, team): pbp_pitchers has no home/away flag, but
## pbp_moments' half convention does -- the team whose pitcher throws during
## 'top' is the HOME team (opponent, the away team, bats first).
team_home_away <- pitchers_raw %>% distinct(game_id, team, mlbam_id) %>%
  inner_join(moments %>% filter(!is.na(pitcher_id)) %>% distinct(game_id, pitcher_id, half),
             by = c('game_id', 'mlbam_id' = 'pitcher_id')) %>%
  distinct(game_id, team, half) %>%
  mutate('is_home' = half == 'top') %>%
  group_by(game_id, team) %>% summarise('is_home' = any(is_home), .groups = 'drop')
game_window <- game_window %>% left_join(team_home_away, by = c('game_id', 'team'))

### =========================================================================
### One matchup at a time
### =========================================================================
### NOTE: `matchup_id` (both in df_start and schedule_<season>.csv) is a
### SCORING-WEEK identifier shared by all 12 teams/6 concurrent head-to-head
### pairings that week -- NOT a unique pairing key (confirmed directly:
### schedule_2025.csv's matchup_id==1 has 6 rows, one per real pairing, with
### 12 distinct team_ids total). The actual head-to-head pairing is one ROW
### of schedule_<season>.csv, keyed by (matchup_id, game_id) -- `game_id`
### here is the fantasy schedule's own per-pairing row id, unrelated to MLB's
### pbp game_id despite the shared column name. build_matchup_wp() therefore
### takes BOTH ids and filters the timeline down to just the two teams in
### that one pairing (the timeline itself bundles the whole week's 12 teams
### under one matchup_id, same as timeline_<season>.csv already does).
build_matchup_wp <- function(mid, fantasy_game_id) {
  sp_range <- df_start %>% filter(matchup_id == mid)
  if (nrow(sp_range) == 0) return(NULL)
  cap <- sp_range$start_cap

  pairing <- schedule_fantasy %>% filter(matchup_id == mid, game_id == fantasy_game_id)
  if (nrow(pairing) == 0) return(NULL)
  team_ids <- c(pairing$home_team_id[1], pairing$away_team_id[1])

  events_this <- timeline %>% filter(matchup_id == mid, team_id %in% team_ids) %>%
    arrange(end_time)
  if (nrow(events_this) == 0) return(NULL)

  ## matchup_start_date/end_date MUST come from df_start's own start_period/
  ## end_period (via the season's scoring-period->date map), NOT from
  ## events_this$game_date -- the timeline only has rows on days with an
  ## actual scoring PLAY, so a matchup's true final day (e.g. a day where
  ## both teams' active players go hitless with no pitching stats) would
  ## silently truncate matchup_end_date early, leaving remaining_future_
  ## games() to keep counting games beyond the real end and mu never
  ## reaching 0 by matchup end. Caught via the matchup-12 gut-check plot: WP
  ## hadn't converged to 0/1 by the last event, and mu_remaining was still
  ## 28-45 points -- clearly wrong for a matchup that had actually finished.
  matchup_start_date <- as.character(season_opening_day + sp_range$start_period[1] - 1)
  matchup_end_date <- as.character(season_opening_day + sp_range$end_period[1] - 1)

  ## roster: which player belongs to which of the two teams, per game_date --
  ## mirrors build_timeline.R's own roster join exactly.
  roster <- daily %>% filter(matchup_id == mid, team_id %in% team_ids, in_lineup) %>%
    select(espn_id = player_id, player, team_id, scoring_period_id, pitcher, batter, start, lineup_id) %>%
    inner_join(
      timeline %>% distinct(game_date) %>%
        mutate('scoring_period_id' = as.integer(as.Date(game_date) - as.Date(matchup_start_date)) + sp_range$start_period),
      by = 'scoring_period_id') %>%
    inner_join(crosswalk, by = 'espn_id') %>%
    distinct(mlbam_id, player, team_id, game_date, pitcher, batter, start, lineup_id)

  ## per (team, game_date) roster snapshot -- which players were ACTUALLY
  ## rostered that specific day, and in what role. NOT a static per-matchup
  ## table: an earlier version computed `players` once from the WHOLE WEEK's
  ## roster data (every mlbam_id who was ever rostered any day that week,
  ## with a single "modal role" collapsed across all 7 days), so a player
  ## added on Thursday was already counted in Monday's very first event's
  ## projection -- real lookahead bias, caught via a direct user question
  ## ("does the model cheat and look ahead to see Luke eventually gets 5
  ## relievers?"). Fixed by keying the roster snapshot to `game_date`
  ## directly: `players_by_team_date[[paste(team_id, game_date)]]` only
  ## contains players who were in_lineup that exact day, with that day's own
  ## role (a player's role can legitimately change day to day -- e.g. an
  ## opener/bulk-guy swap between SP and RP slots -- so role is NOT modal
  ## across the week either, it's read fresh per day from that day's
  ## lineup_id). compute_team_mu_sigma2 looks this up by as_of_date (already
  ## passed in) instead of a single week-long `players_by_team`.
  daily_roster <- roster %>%
    mutate('role' = case_when(batter ~ 'batter', pitcher & lineup_id == 14 ~ 'SP', pitcher ~ 'RP', TRUE ~ NA_character_)) %>%
    filter(!is.na(role)) %>%
    distinct(mlbam_id, team_id, game_date, role)
  players_by_team_date <- split(daily_roster, with(daily_roster, paste(team_id, game_date)))
  players_for <- function(tid, as_of_date) {
    key <- paste(tid, as_of_date)
    out <- players_by_team_date[[key]]
    if (is.null(out)) return(daily_roster[0, ])
    out
  }

  ## --- roster-change day markers -------------------------------------------------
  ## The per-day roster fix above (daily_roster/players_for) makes a Thursday
  ## add correctly start counting on Thursday instead of retroactively from
  ## Monday -- but that jump was still landing at whatever timestamp the
  ## NEXT real scoring play happened to occur, silently attributing a roster
  ## move's projection change to an unrelated play. A user asked for these
  ## to be their own explicit, visible events instead. Every real MLB game
  ## starts well after 8am ET, so 8am ET on each day is a safe "start of
  ## day" timestamp with zero risk of colliding with real game action
  ## (cheaper and just as correct as deriving it from that day's actual
  ## earliest game_start_time). For each day in the matchup window, compare
  ## that day's rostered mlbam_id set (any role) per team against the PRIOR
  ## day's -- if it changed at all (add or drop), emit exactly one
  ## `roster_change` marker for that team at 8am ET that day.
  ## Returns a data frame (one row per change day, for team `tid`) with the
  ## day, and comma-joined `added`/`dropped` PLAYER NAMES (not just the fact
  ## that something changed) -- used to make each roster_change marker's
  ## chart tooltip name the actual move, not just flag that one occurred.
  ##
  ## IMPORTANT: this comparison must use FULL roster membership (any row for
  ## that player that day, active OR benched), NOT the `in_lineup`-filtered
  ## `roster` table used everywhere else in this file. `daily_stats`' own
  ## in_lineup flag is a direct function of lineup_id (16/17 = bench/IL,
  ## always FALSE; every other lineup_id is always TRUE) -- filtering on it
  ## drops a benched player's row entirely for that day, which made a simple
  ## start/sit decision look exactly like a drop-then-re-add. Confirmed
  ## directly: Jordan Lawlar (team 4) had a real daily_stats row every day
  ## 84-87 but with in_lineup=FALSE on day 86 (lineup_id=16, bench) -- the
  ## `roster`-based version showed him "dropped" on 86 and "added" on 87,
  ## when he was on the roster the whole time, just benched one day. Caught
  ## via a direct user question ("are we mixing up dropped/added players and
  ## players being activated?"). full_roster below has NO in_lineup filter.
  matchup_dates_seq <- as.character(seq(as.Date(matchup_start_date), as.Date(matchup_end_date), by = 'day'))
  eight_am_et <- function(date_str) as.POSIXct(paste(date_str, '08:00:00'), tz = 'America/New_York')
  full_roster <- daily %>% filter(matchup_id == mid, team_id %in% team_ids) %>%
    select(espn_id = player_id, player, team_id, scoring_period_id) %>%
    inner_join(
      timeline %>% distinct(game_date) %>%
        mutate('scoring_period_id' = as.integer(as.Date(game_date) - as.Date(matchup_start_date)) + sp_range$start_period),
      by = 'scoring_period_id') %>%
    inner_join(crosswalk, by = 'espn_id') %>%
    distinct(mlbam_id, player, team_id, game_date)
  roster_set_by_team_date <- full_roster %>%
    group_by(team_id, game_date) %>%
    summarise('roster_set' = list(sort(mlbam_id)), 'name_by_id' = list(setNames(player, mlbam_id)), .groups = 'drop')
  roster_change_days <- function(tid) {
    sets <- setNames(vector('list', length(matchup_dates_seq)), matchup_dates_seq)
    names_by_day <- setNames(vector('list', length(matchup_dates_seq)), matchup_dates_seq)
    for (d in matchup_dates_seq) {
      row <- roster_set_by_team_date %>% filter(team_id == tid, game_date == d)
      sets[[d]] <- if (nrow(row) > 0) row$roster_set[[1]] else integer(0)
      names_by_day[[d]] <- if (nrow(row) > 0) row$name_by_id[[1]] else character(0)
    }
    out <- tibble('game_date' = character(0), 'added' = character(0), 'dropped' = character(0))
    for (i in seq_along(matchup_dates_seq)) {
      d <- matchup_dates_seq[i]
      if (i == 1) next  ## the matchup's first day is never a "change" -- there's no prior day to compare against
      prev <- sets[[matchup_dates_seq[i - 1]]]
      cur <- sets[[d]]
      if (identical(cur, prev)) next
      added_ids <- setdiff(cur, prev); dropped_ids <- setdiff(prev, cur)
      added_names <- paste(unname(names_by_day[[d]][as.character(added_ids)]), collapse = ', ')
      dropped_names <- paste(unname(names_by_day[[matchup_dates_seq[i - 1]]][as.character(dropped_ids)]), collapse = ', ')
      out <- bind_rows(out, tibble('game_date' = d, 'added' = added_names, 'dropped' = dropped_names))
    }
    out
  }

  ## rostered-days set per player (which dates they were actually rostered,
  ## used to gate future-day projection -- a player only counts toward a
  ## team's future production on days they're actually in that team's lineup)
  rostered_dates <- roster %>% distinct(mlbam_id, game_date)

  ## each player's own MLB team-game schedule intersected with the matchup
  ## window, used for future-game counts (batters + SP fill-to-cap denominator
  ## is start_cap, not schedule, but future-game AVAILABILITY still gates RP
  ## rate and batter future PAs).
  player_mlb_team <- bind_rows(
    batter_team_by_game %>% filter(game_date >= matchup_start_date, game_date <= matchup_end_date) %>%
      select(mlbam_id, game_date, team),
    pitchers_raw %>% filter(game_date >= matchup_start_date, game_date <= matchup_end_date) %>%
      select(mlbam_id, game_date, team)) %>% distinct()

  ## a player's MLB team can differ by game_date within the matchup (rare
  ## trades) -- keep his LATEST known team as of the matchup, used to look up
  ## each of his team's remaining scheduled dates for the whole window.
  player_current_team <- player_mlb_team %>% group_by(mlbam_id) %>% slice_max(game_date, n = 1, with_ties = FALSE) %>%
    ungroup() %>% select(mlbam_id, team)

  ## Every one of a player's rostered-team GAMES in the matchup window,
  ## keyed by game_id (not team/game_date -- see game_window's header note
  ## for why: a suspended-and-resumed game or a real doubleheader breaks any
  ## lookup collapsed to one row per (team, game_date)). Two views built from
  ## the same base: `player_games` covers only his ACTUALLY-ROSTERED dates
  ## (used to find his currently in-progress game); `player_future_games`
  ## covers his team's FULL remaining schedule in the matchup window (used
  ## for future-game counts, gated purely on that game's own end timestamp,
  ## never a calendar-date comparison -- the fix for the earlier day-
  ## boundary cliff).
  player_games <- rostered_dates %>%
    inner_join(player_mlb_team, by = c('mlbam_id', 'game_date')) %>%
    inner_join(game_window, by = c('team', 'game_date'), relationship = 'many-to-many') %>%
    select(mlbam_id, game_id, game_date, game_start_time, game_end_time, is_home)
  player_games_by_player <- split(player_games, player_games$mlbam_id)
  active_game_as_of <- function(pid, as_of_time) {
    pg <- player_games_by_player[[as.character(pid)]]
    if (is.null(pg)) return(NULL)
    idx <- which(pg$game_start_time <= as_of_time & (is.na(pg$game_end_time) | pg$game_end_time > as_of_time))
    if (length(idx) == 0) return(NULL)
    pg[idx[1], ]
  }

  ## batter production inputs, keyed by player (named-vector lookups)
  bat_dist <- prod_bat_player %>% filter(mlbam_id %in% daily_roster$mlbam_id[daily_roster$role == 'batter']) %>%
    select(mlbam_id, modal_slot, shrunk_mean_pts, shrunk_var_pts)
  bat_slot_by_player <- setNames(bat_dist$modal_slot, bat_dist$mlbam_id)
  bat_mean_by_player <- setNames(bat_dist$shrunk_mean_pts, bat_dist$mlbam_id)
  bat_var_by_player <- setNames(bat_dist$shrunk_var_pts, bat_dist$mlbam_id)

  ## a "future" game only stops counting once as_of_time has actually passed
  ## ITS OWN real end timestamp (game_end_time, from game_window, unique per
  ## game_id) -- never a calendar-date string comparison. This is what fixes
  ## the day-boundary cliff: each of a team's games drops out of the
  ## projection individually, at its own real conclusion time, not all at
  ## once the moment ANY event (possibly for the other team, in an unrelated
  ## game) happens to be labeled with a later calendar date.
  player_future_games <- rostered_dates %>%
    distinct(mlbam_id) %>%
    inner_join(player_current_team, by = 'mlbam_id') %>%
    inner_join(game_window, by = 'team', relationship = 'many-to-many') %>%
    filter(game_date >= matchup_start_date, game_date <= matchup_end_date) %>%
    distinct(mlbam_id, game_id, game_end_time)
  future_games_by_player <- split(player_future_games$game_end_time, player_future_games$mlbam_id)
  remaining_future_games <- function(pid, as_of_time) {
    fg <- future_games_by_player[[as.character(pid)]]
    if (is.null(fg)) return(0L)
    sum(is.na(fg) | fg > as_of_time)
  }

  ## rostered-today lookup: TRUE iff (pid, game_date) is a key in rostered_dates
  ## a named LOGICAL vector's `[[` throws "subscript out of bounds" on a
  ## missing name (unlike a named list, which returns NULL) -- use `[`
  ## (returns NA on a miss) instead, throughout this file, for any named-
  ## vector lookup that isn't guaranteed to have every key present.
  rostered_today_key <- setNames(rep(TRUE, nrow(rostered_dates)), with(rostered_dates, paste(mlbam_id, game_date)))
  played_today_fn <- function(pid, as_of_date) {
    isTRUE(unname(rostered_today_key[paste(pid, as_of_date)]))
  }

  ## --- per-event walk -----------------------------------------------------
  team_a <- team_ids[1]; team_b <- team_ids[2]
  starts_used <- c(0, 0); names(starts_used) <- as.character(team_ids)
  current_day <- NA_character_
  realized <- c(0, 0); names(realized) <- as.character(team_ids)

  ## --- merge in synthetic roster-change markers -----------------------------------
  ## Build one combined, time-ordered event stream: every real scoring play PLUS
  ## one synthetic `roster_change` row per team per day its roster actually
  ## changed (8am ET that day -- see roster_change_days() above). Merging
  ## up front (rather than post-hoc splicing into `out`) keeps the main walk
  ## below a single straightforward sequential pass, so wp_before/wp_delta
  ## chaining (out[[i-1]]$wp) stays correct across both real and synthetic
  ## rows without a separate re-sort-and-recompute pass.
  ## `description` carries the human-readable move ("Added: X | Dropped: Y")
  ## for a roster_change row, and the real play's own description for a
  ## normal timeline row -- both flow through to the same output column so
  ## viz_timeline.R's hover text can show it without a separate join.
  build_roster_change_rows <- function(tid) {
    rc <- roster_change_days(tid)
    if (nrow(rc) == 0) return(tibble('end_time' = as.POSIXct(character(0)), 'event' = character(0),
                                      'team_id' = numeric(0), 'mlbam_id' = numeric(0),
                                      'game_date' = character(0), 'running_team_total' = numeric(0),
                                      'description' = character(0)))
    desc <- with(rc, ifelse(added != '' & dropped != '', paste0('Added: ', added, ' | Dropped: ', dropped),
                      ifelse(added != '', paste0('Added: ', added),
                      ifelse(dropped != '', paste0('Dropped: ', dropped), 'Roster change'))))
    tibble('end_time' = eight_am_et(rc$game_date), 'event' = 'roster_change', 'team_id' = tid,
           'mlbam_id' = NA_real_, 'game_date' = NA_character_, 'running_team_total' = NA_real_,
           'description' = desc)
  }
  events_this <- bind_rows(
    events_this %>% select(end_time, event, team_id, mlbam_id, game_date, running_team_total, description),
    build_roster_change_rows(team_a), build_roster_change_rows(team_b)) %>%
    arrange(end_time)

  ## per-event snapshot of realized totals (from the timeline's own running
  ## totals -- last value wins per team as of each event's end_time; a
  ## synthetic roster_change row's own running_team_total is NA and must
  ## never overwrite `realized`, handled in the loop below)
  n_events <- nrow(events_this)
  out <- vector('list', n_events)

  ## SP starts-used tracking, keyed by each start's REAL begin timestamp
  ## (game_start_time from game_window), not by calendar game_date. An
  ## earlier version counted a whole day's starts as "used" starting from
  ## the FIRST event of that calendar day, hours before those specific games
  ## had actually begun in real time -- so the projection would drop a
  ## future start's full credit (~13 pts) hours early, with no offsetting
  ## live-state credit yet (since the game genuinely hadn't started), a real
  ## ~25-30pt illegitimate cliff. Caught via repeated user pushback that ANY
  ## jump that large is never legitimate: "if 2 starts start at the same
  ## time, we should go from projected to in-progress with a ppg of ~13.5,
  ## not lose the credit outright." Fixed by tracking each start's own real
  ## begin timestamp and counting "starts used as of as_of_time" via a
  ## sorted-timestamp vector + binary search (sum(ts <= as_of_time)), so a
  ## start only ever counts against the cap from the exact moment it truly
  ## begins -- by which point the SP opening-state fix above has ALREADY
  ## swapped that pitcher from the future-start branch to the live-state
  ## branch (both roughly ~13-14pts), so no net loss occurs at the crossing.
  sp_starts_all <- pitchers_raw %>% filter(mlb_gs == 1, game_date >= matchup_start_date, game_date <= matchup_end_date) %>%
    inner_join(roster %>% filter(lineup_id == 14) %>% distinct(mlbam_id, team_id, game_date),
               by = c('mlbam_id', 'game_date')) %>%
    distinct(team_id, game_date, mlbam_id, game_id) %>%
    inner_join(game_window %>% distinct(game_id, game_start_time), by = 'game_id') %>%
    arrange(game_start_time)

  starts_ts_a <- sort((sp_starts_all %>% filter(team_id == team_a))$game_start_time)
  starts_ts_b <- sort((sp_starts_all %>% filter(team_id == team_b))$game_start_time)
  starts_used_as_of <- function(ts_vec, as_of_time) {
    if (length(ts_vec) == 0) return(0L)
    sum(ts_vec <= as_of_time)
  }

  mean_outs_rp <- prod_pit %>% filter(role_bucket == 'relief') %>% pull(mean_outs)

  ## most-recent-as-of-time row from an already-sorted-by-end_time player-day
  ## split (see batter_state_by_player_day / pitcher_state_by_player_day
  ## above) -- a linear scan bounded by that one player's PAs/pitches that day
  ## (usually well under a dozen rows), not a filter over the full stream.
  last_state_as_of <- function(split_list, pid, as_of_date, as_of_time) {
    df <- split_list[[paste(pid, as_of_date)]]
    if (is.null(df)) return(NULL)
    idx <- which(df$end_time <= as_of_time)
    if (length(idx) == 0) return(NULL)
    df[max(idx), ]
  }

  compute_team_mu_sigma2 <- function(tid, as_of_date, as_of_time) {
    my_players <- players_for(tid, as_of_date)
    mu_total <- 0; var_total <- 0

    ## --- batters ---
    for (pid in my_players$mlbam_id[my_players$role == 'batter']) {
      mean_pa <- unname(bat_mean_by_player[as.character(pid)])
      if (is.na(mean_pa)) next
      slot_i <- unname(bat_slot_by_player[as.character(pid)])
      var_pa <- unname(bat_var_by_player[as.character(pid)])

      ## which of this player's rostered games (if any) is IN PROGRESS right
      ## now (his own game's real start <= as_of_time < its real end),
      ## checked directly against as_of_time rather than a shared as_of_date
      ## string -- see player_games/active_game_as_of's header note above for
      ## why the date-string version broke when concurrent games carried
      ## different game_date labels.
      ag <- active_game_as_of(pid, as_of_time)

      if (!is.null(ag)) {
        st <- last_state_as_of(batter_state_by_player_day, pid, ag$game_date[1], as_of_time)
        if (is.null(st)) {
          ## hasn't batted yet in this game -- use its OPENING state, so his
          ## credit starts equal to the future-game estimate at first pitch
          ## and decays smoothly from there (the fix for the "flat until a
          ## lump-sum drop at game end" cliff).
          half_today <- if (isTRUE(ag$is_home[1])) 'bottom' else 'top'
          st <- list('inning_bucket' = 1, 'half' = half_today, 'outs_before' = 0)
        }
        key <- paste(st$inning_bucket[1], st$half[1], st$outs_before[1], slot_i)
        exp_pa <- unname(remaining_pa_by_key[key])
        if (is.na(exp_pa)) {
          exp_pa <- unname(remaining_pa_coarse_by_key[paste(st$inning_bucket[1], st$half[1], slot_i)])
        }
        if (!is.na(exp_pa)) {
          mu_total <- mu_total + exp_pa * mean_pa
          var_total <- var_total + exp_pa * var_pa
        }
      }
      ## future-game count already excludes an ended game (remaining_future_
      ## games checks the game's END timestamp) but an IN-PROGRESS game (just
      ## credited above via the live-state branch) still counts as "future"
      ## there -- exclude it explicitly so it's never double-counted.
      n_future <- remaining_future_games(pid, as_of_time)
      if (!is.null(ag)) n_future <- max(0, n_future - 1)
      if (n_future > 0) {
        fg <- unname(full_game_pa_by_slot[as.character(slot_i)])
        fg <- if (is.na(fg)) FULL_GAME_PA_FALLBACK else fg
        mu_total <- mu_total + n_future * fg * mean_pa
        var_total <- var_total + n_future * fg * var_pa
      }
    }

    ## --- starting pitchers ---
    ## `cap - used` is a TEAM-WIDE remaining-starts budget (3a: fill to
    ## exactly matchup start_cap), not a per-pitcher one. An earlier version
    ## computed `min(n_future, cap - used)` fresh for EACH rostered SP
    ## independently and summed across all of them -- so a team with e.g. 9
    ## rostered SPs and a 5-start remaining budget could credit up to 5
    ## projected starts to EVERY one of those 9 pitchers, 45 total, instead
    ## of splitting one 5-start budget across the roster. Caught by build a
    ## user-requested per-event audit table (audit_matchup.R) showing
    ## n_sp_remaining as high as 33-37 for a single 7-day, 8-cap matchup --
    ## obviously impossible, and the direct cause of the "SP block" jumps on
    ## the matchup-12 chart (a single event flipping 4 different SPs from
    ## in-progress-or-untracked to the future-start branch at once, each
    ## independently claiming close to the full remaining budget). Fixed by
    ## tracking ONE shared `budget_left` that decrements as each SP's
    ## projected starts are assigned, in roster order (arbitrary but
    ## deterministic -- who specifically starts each remaining game isn't
    ## resolvable from current information, only the AGGREGATE remaining-
    ## starts count is, matching 3a's fill-to-cap design).
    ## Like the RP fix above: a starter's TODAY (if he's currently live) and
    ## his LATER-in-the-week starts are not mutually exclusive -- a pitcher
    ## can start once today and again later in the matchup. An earlier
    ## if/else version dropped every one of his future starts the instant he
    ## became active today, the same class of bug the RP branch had.
    budget_left <- max(0, cap - starts_used[[as.character(tid)]])
    for (pid in my_players$mlbam_id[my_players$role == 'SP']) {
      ## key the live-state lookup off THIS pitcher's own active game_date
      ## (via active_game_as_of), not the shared as_of_date -- see the
      ## batter loop's identical fix above for why a shared as_of_date
      ## breaks when concurrent games carry different game_date labels.
      ag_sp <- active_game_as_of(pid, as_of_time)
      st <- if (!is.null(ag_sp)) last_state_as_of(pitcher_state_by_player_day, pid, ag_sp$game_date[1], as_of_time) else NULL
      if (!is.null(ag_sp)) {
        ## his game has STARTED. If he hasn't thrown a recorded pitch yet
        ## (st is NULL), value him at the OPENING state (outs=0/er=0/pitch_
        ## count=0/empty bases) rather than falling through to the future-
        ## games branch -- that branch's per-game budget decrement (below)
        ## would otherwise zero him out the instant his game starts, before
        ## he's actually thrown a pitch (caught via the user-requested audit
        ## table: n_sp_remaining/sp_points dropping to 0 for a start that
        ## had simply just begun, a ~26pt single-event cliff on the
        ## matchup-12 chart). starter_bonus_mean_var(0,0,0,'empty') is
        ## IDENTICAL to future_start_bonus_mean_var() by construction (both
        ## call the same models at the same fixed state), and rest_of_start_
        ## mean_vec['0'] is the empirical rest-of-start mean from the very
        ## first out -- together within ~1pt of the future-start estimate,
        ## so this transition is smooth (same fix pattern as the batter loop
        ## above), unlike falling through to a zero.
        if (is.null(st)) st <- list('outs_so_far' = 0, 'er_so_far' = 0, 'pitch_count' = 0, 'base_state' = 'empty')
        ob <- min(floor(st$outs_so_far[1] / 3) * 3, rest_of_start_max_bucket)
        base_mean <- unname(rest_of_start_mean_vec[as.character(ob)])
        base_var <- unname(rest_of_start_var_vec[as.character(ob)])
        bonus <- starter_bonus_mean_var(st$outs_so_far[1], st$er_so_far[1], st$pitch_count[1], st$base_state[1])
        mu_total <- mu_total + base_mean + bonus$mean
        var_total <- var_total + base_var + bonus$var
      }
      if (budget_left > 0) {
        n_future <- remaining_future_games(pid, as_of_time)
        if (!is.null(ag_sp)) n_future <- max(0, n_future - 1)
        proj_starts <- min(n_future, budget_left)
        if (proj_starts > 0) {
          fut <- future_start_bonus_mean_var()
          mu_total <- mu_total + proj_starts * (sp_mean_base + fut$mean)
          var_total <- var_total + proj_starts * (sp_var_base + fut$var)
          budget_left <- budget_left - proj_starts
        }
      }
    }

    ## --- relief pitchers ---
    ## A reliever's TOTAL remaining-week projection is the sum of (a) his
    ## current game, if one is live right now, and (b) his remaining FUTURE
    ## games later in the week -- these are NOT mutually exclusive. An
    ## earlier version used if/else: live-state OR future-games, never both,
    ## so a reliever who was live in a save situation (a real, sometimes
    ## sharply negative live EV) had his entire week's projection collapse
    ## to just that one live number, silently dropping every one of his
    ## later-in-the-week appearances until his current outing ended -- a
    ## user-caught bug: "at t1, his projected points for the week are
    ## live_EV + rest_of_week; at t2, it's just rest_of_week (his appearance
    ## is now locked into realized) -- the CHANGE should be small, not a
    ## ~8pt swing from dropping the whole future estimate mid-appearance."
    ## Fixed by running both pieces unconditionally: live-state credit for
    ## the CURRENT game if one is active (0 if he simply hasn't entered it),
    ## plus future-games credit for every OTHER remaining game -- explicitly
    ## excluding the current active game from the future count (mirroring
    ## the batter loop's identical n_future-1 adjustment above) so it's
    ## never counted in both places at once.
    for (pid in my_players$mlbam_id[my_players$role == 'RP']) {
      ag_rp <- active_game_as_of(pid, as_of_time)
      st <- if (!is.null(ag_rp)) last_state_as_of(pitcher_state_by_player_day, pid, ag_rp$game_date[1], as_of_time) else NULL
      if (!is.null(st)) {
        ## reliever remaining base pts: RP's own flat per-appearance mean/var
        ## scaled by the fraction of a typical appearance remaining (not the
        ## starter rest_of_start table, a different population/shape) --
        ## approximate remaining fraction via outs_so_far vs the league mean
        ## relief-appearance out count.
        frac_left <- max(0, 1 - st$outs_so_far[1] / mean_outs_rp)
        rem_mean <- rp_mean_base * frac_left
        rem_var <- rp_var_base * frac_left
        ec <- reliever_entry_by_game_player[[paste(st$game_id[1], pid)]]
        if (!is.null(ec)) {
          ## runs_since_entry approximated by this pitcher's own earned runs
          ## since entry (er_so_far) -- close enough for the live in-progress
          ## case; same simplification used for starters' ER tracking above.
          bonus <- reliever_bonus_mean_var(ec$entry_inning[1], ec$entry_margin[1], ec$entry_outs[1], ec$entry_base_state[1],
                                            st$outs_so_far[1], st$er_so_far[1], st$base_state[1])
        } else {
          bonus <- list('mean' = 0, 'var' = 0)
        }
        mu_total <- mu_total + rem_mean + bonus$mean
        var_total <- var_total + rem_var + bonus$var
      }
      n_future <- remaining_future_games(pid, as_of_time)
      if (!is.null(ag_rp)) n_future <- max(0, n_future - 1)
      if (n_future > 0) {
        rate <- unname(rp_rate_by_player[as.character(pid)])
        if (is.na(rate)) rate <- league_rp_rate
        exp_apps <- n_future * rate
        fut <- future_relief_bonus_mean_var()
        mu_total <- mu_total + exp_apps * (rp_mean_base + fut$mean)
        var_total <- var_total + exp_apps * (rp_var_base + fut$var)
      }
    }

    list('mu' = mu_total, 'var' = max(var_total, 1e-6))
  }

  for (i in seq_len(n_events)) {
    ev <- events_this[i, ]
    tid <- as.character(ev$team_id)

    ## a synthetic roster_change row has NA game_date (it isn't tied to any
    ## real pbp game) -- derive its own as_of_date from its 8am-ET end_time
    ## instead, so compute_team_mu_sigma2/current_day still advance normally.
    ev_game_date <- if (!is.na(ev$game_date)) ev$game_date else as.character(as.Date(ev$end_time, tz = 'America/New_York'))
    if (!is.na(ev_game_date)) current_day <- ev_game_date

    ## cumulative REAL starts used as of THIS EVENT'S ACTUAL TIMESTAMP (not
    ## calendar-day granularity -- see starts_used_as_of's header note above
    ## for why that broke) -- gates the projection's fill-to-cap piece (3a).
    ## NOTE: the REALIZED-side pro-rated crossing adjustment (rescaling an
    ## over-cap day's already-counted points -- see start_cap.R's crossing_
    ## fraction()) is not yet applied to `realized` here, since the
    ## timeline's running_team_total isn't split out by stat/player at this
    ## granularity; the projection-side fill-to-cap gating (which IS applied,
    ## below) already prevents the engine from ever projecting an over-cap
    ## start as new production. Tracked as a follow-up refinement.
    starts_used[[as.character(team_a)]] <- starts_used_as_of(starts_ts_a, ev$end_time)
    starts_used[[as.character(team_b)]] <- starts_used_as_of(starts_ts_b, ev$end_time)

    ## a synthetic roster_change row's running_team_total is NA -- realized
    ## totals only ever change on a REAL scoring play, never a roster move,
    ## so `realized` must be left untouched here rather than overwritten.
    if (!is.na(ev$running_team_total)) realized[[tid]] <- ev$running_team_total

    wp_before <- if (i == 1) NA_real_ else out[[i - 1]]$wp

    mu_a <- compute_team_mu_sigma2(team_a, ev_game_date, ev$end_time)
    mu_b <- compute_team_mu_sigma2(team_b, ev_game_date, ev$end_time)

    total_a <- realized[[as.character(team_a)]] + mu_a$mu
    total_b <- realized[[as.character(team_b)]] + mu_b$mu
    sigma_comb <- sqrt(mu_a$var + mu_b$var)
    wp_after <- if (sigma_comb <= 0) as.numeric(total_a > total_b) else
      pnorm((total_a - total_b) / sigma_comb)

    out[[i]] <- list('matchup_id' = mid, 'fantasy_game_id' = fantasy_game_id,
                      'end_time' = ev$end_time, 'mlbam_id' = ev$mlbam_id,
                      'event' = ev$event, 'description' = ev$description, 'team_id' = ev$team_id,
                      'wp_before' = if (is.na(wp_before)) NA_real_ else wp_before,
                      'wp_after' = wp_after, 'wp_delta' = if (is.na(wp_before)) NA_real_ else wp_after - wp_before,
                      'wp' = wp_after, 'mu_remaining_a' = mu_a$mu, 'sigma_remaining_a' = sqrt(mu_a$var),
                      'mu_remaining_b' = mu_b$mu, 'sigma_remaining_b' = sqrt(mu_b$var),
                      'team_a' = team_a, 'team_b' = team_b)
  }

  ## --- synthetic matchup-end event -----------------------------------------
  ## The timeline only has rows on actual scoring PLAYS, so the very last
  ## real event of a finished matchup always looks "mid-game" to the engine
  ## (the batter who made the last recorded out could, as far as the model
  ## knows, still come up again) -- WP asymptotes toward but never exactly
  ## hits 0/1. Caught via a user gut-check on the canonical Zach-vs-Luke
  ## matchup 12 (2026): the last real event's mu_remaining was still ~28/45
  ## points for a matchup that had, in fact, already fully finished (that
  ## last game's last play was the true final PA of the whole week). Since a
  ## matchup counted as COMPLETE (last event's game_date == matchup_end_date,
  ## i.e. PBP coverage reaches the matchup's real last scheduled day, not
  ## just a coverage-window truncation) has a known, fixed final score, this
  ## appends one more row immediately after real end_time with mu/sigma
  ## forced to 0 for both teams -- the correct "matchup has now definitively
  ## ended" state, giving wp_after == 0 or 1 by construction.
  if (n_events > 0 && !is.na(matchup_end_date) && current_day >= matchup_end_date) {
    ## last_ev$end_time is the only thing used below (the terminal row's own
    ## timestamp) -- events_this[n_events,] is virtually always a real event
    ## (8am-ET roster markers sort before same-day game action), but use
    ## end_time directly rather than relying on that ordering assumption.
    last_ev <- events_this[n_events, ]
    total_a <- realized[[as.character(team_a)]]
    total_b <- realized[[as.character(team_b)]]
    wp_final <- as.numeric(total_a > total_b)  ## ties: 0 (matches total_a > total_b's FALSE on equality)
    out[[n_events + 1]] <- list('matchup_id' = mid, 'fantasy_game_id' = fantasy_game_id,
                                 'end_time' = last_ev$end_time, 'mlbam_id' = NA_real_,
                                 'event' = 'matchup_end', 'description' = 'Matchup complete', 'team_id' = NA_real_,
                                 'wp_before' = out[[n_events]]$wp, 'wp_after' = wp_final,
                                 'wp_delta' = wp_final - out[[n_events]]$wp,
                                 'wp' = wp_final, 'mu_remaining_a' = 0, 'sigma_remaining_a' = 0,
                                 'mu_remaining_b' = 0, 'sigma_remaining_b' = 0,
                                 'team_a' = team_a, 'team_b' = team_b)
  }

  bind_rows(out)
}

## every real head-to-head pairing this season with complete PBP coverage:
## one row per (matchup_id [scoring week], game_id [fantasy pairing row]).
pairings <- schedule_fantasy %>% filter(matchup_id %in% unique(timeline$matchup_id)) %>%
  distinct(matchup_id, game_id) %>% arrange(matchup_id, game_id)

message(glue('Building win probabilities for season {season}, {nrow(pairings)} matchup pairings across weeks ',
             '{paste(sort(unique(pairings$matchup_id)), collapse = \", \")}'))

wp_all <- map2_dfr(pairings$matchup_id, pairings$game_id, function(mid, fgid) {
  message(glue('  week {mid}, pairing {fgid}...'))
  tryCatch(build_matchup_wp(mid, fgid), error = function(e) {
    message(glue('    FAILED: {conditionMessage(e)}')); NULL
  })
})

write_csv(wp_all, file.path(data_dir, glue('win_prob_{season}.csv')))
message(glue('\nWrote {nrow(wp_all)} rows to win_prob_{season}.csv across {n_distinct(wp_all$matchup_id)} matchups'))
