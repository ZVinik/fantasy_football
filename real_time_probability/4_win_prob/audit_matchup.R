### Diagnostic: per-event, per-team audit table for one matchup pairing --
### NOT part of the production pipeline. Built to answer directly "what is
### driving projected_ending_score at each moment" after repeated guessing
### at root causes wasn't good enough. Reuses win_prob.R's full setup
### (sourced verbatim) but re-implements compute_team_mu_sigma2 with the
### SAME logic, instrumented to also return per-category counts/points:
###   n_pa_remaining, pa_points, n_sp_remaining, sp_points,
###   n_rp_remaining, rp_points
### Output columns: end_time, event, team_id, game_id, realized_score,
###   n_pa_remaining, n_sp_remaining, n_rp_remaining,
###   pa_points, sp_points, rp_points, mu_remaining, projected_ending_score
###
### Run: Rscript real_time_probability/4_win_prob/audit_matchup.R <matchup_id> <fantasy_game_id> <season>
suppressMessages(library(tidyverse))
library(here)
library(glue)

args <- commandArgs(trailingOnly = TRUE)
mid <- if (length(args) >= 1) as.integer(args[1]) else 12
fantasy_game_id <- if (length(args) >= 2) as.integer(args[2]) else 69
season <- if (length(args) >= 3) as.integer(args[3]) else 2026

## source win_prob.R's setup (everything up to the driver block) verbatim,
## so this diagnostic always matches the current production logic exactly.
src <- readLines(here('real_time_probability/4_win_prob/win_prob.R'))
commandArgs <- function(trailingOnly = TRUE) as.character(season)
cut_idx <- grep('^pairings <-', src)
eval(parse(text = src[1:(cut_idx - 1)]), envir = globalenv())

sp_range <- df_start %>% filter(matchup_id == mid)
cap <- sp_range$start_cap
pairing <- schedule_fantasy %>% filter(matchup_id == mid, game_id == fantasy_game_id)
team_ids <- c(pairing$home_team_id[1], pairing$away_team_id[1])
team_a <- team_ids[1]; team_b <- team_ids[2]
matchup_start_date <- as.character(season_opening_day + sp_range$start_period[1] - 1)
matchup_end_date <- as.character(season_opening_day + sp_range$end_period[1] - 1)

events_this <- timeline %>% filter(matchup_id == mid, team_id %in% team_ids) %>% arrange(end_time)

roster <- daily %>% filter(matchup_id == mid, team_id %in% team_ids, in_lineup) %>%
  select(espn_id = player_id, team_id, scoring_period_id, pitcher, batter, start, lineup_id) %>%
  inner_join(
    timeline %>% distinct(game_date) %>%
      mutate('scoring_period_id' = as.integer(as.Date(game_date) - as.Date(matchup_start_date)) + sp_range$start_period),
    by = 'scoring_period_id') %>%
  inner_join(crosswalk, by = 'espn_id') %>%
  distinct(mlbam_id, team_id, game_date, pitcher, batter, start, lineup_id)

## per (team, game_date) roster snapshot, NOT a static per-matchup table --
## see win_prob.R's identical fix for the full explanation (an earlier
## version computed roster membership once for the whole week, so a
## Thursday add was already counted in Monday's first event -- lookahead
## bias caught via a direct user question).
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

rostered_dates <- roster %>% distinct(mlbam_id, game_date)
player_mlb_team <- bind_rows(
  batter_team_by_game %>% filter(game_date >= matchup_start_date, game_date <= matchup_end_date) %>%
    select(mlbam_id, game_date, team),
  pitchers_raw %>% filter(game_date >= matchup_start_date, game_date <= matchup_end_date) %>%
    select(mlbam_id, game_date, team)) %>% distinct()
player_current_team <- player_mlb_team %>% group_by(mlbam_id) %>% slice_max(game_date, n = 1, with_ties = FALSE) %>%
  ungroup() %>% select(mlbam_id, team)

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

bat_dist <- prod_bat_player %>% filter(mlbam_id %in% daily_roster$mlbam_id[daily_roster$role == 'batter']) %>%
  select(mlbam_id, modal_slot, shrunk_mean_pts, shrunk_var_pts)
bat_slot_by_player <- setNames(bat_dist$modal_slot, bat_dist$mlbam_id)
bat_mean_by_player <- setNames(bat_dist$shrunk_mean_pts, bat_dist$mlbam_id)
bat_var_by_player <- setNames(bat_dist$shrunk_var_pts, bat_dist$mlbam_id)

last_state_as_of <- function(split_list, pid, as_of_date, as_of_time) {
  df <- split_list[[paste(pid, as_of_date)]]
  if (is.null(df)) return(NULL)
  idx <- which(df$end_time <= as_of_time)
  if (length(idx) == 0) return(NULL)
  df[max(idx), ]
}

mean_outs_rp <- prod_pit %>% filter(role_bucket == 'relief') %>% pull(mean_outs)

## keyed by each start's REAL begin timestamp, not calendar game_date -- see
## win_prob.R's identical fix for the full explanation (an earlier version
## counted a whole day's starts as "used" from that day's first event,
## hours before the specific games had actually begun).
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

### --- instrumented per-team breakdown -------------------------------------------
audit_team <- function(tid, as_of_date, as_of_time, used) {
  my_players <- players_for(tid, as_of_date)
  n_pa <- 0; pa_pts <- 0
  n_sp <- 0; sp_pts <- 0
  n_rp <- 0; rp_pts <- 0

  for (pid in my_players$mlbam_id[my_players$role == 'batter']) {
    mean_pa <- unname(bat_mean_by_player[as.character(pid)])
    if (is.na(mean_pa)) next
    slot_i <- unname(bat_slot_by_player[as.character(pid)])
    ag <- active_game_as_of(pid, as_of_time)
    if (!is.null(ag)) {
      st <- last_state_as_of(batter_state_by_player_day, pid, ag$game_date[1], as_of_time)
      if (is.null(st)) {
        half_today <- if (isTRUE(ag$is_home[1])) 'bottom' else 'top'
        st <- list('inning_bucket' = 1, 'half' = half_today, 'outs_before' = 0)
      }
      key <- paste(st$inning_bucket[1], st$half[1], st$outs_before[1], slot_i)
      exp_pa <- unname(remaining_pa_by_key[key])
      if (is.na(exp_pa)) exp_pa <- unname(remaining_pa_coarse_by_key[paste(st$inning_bucket[1], st$half[1], slot_i)])
      if (!is.na(exp_pa)) { n_pa <- n_pa + exp_pa; pa_pts <- pa_pts + exp_pa * mean_pa }
    }
    n_future <- remaining_future_games(pid, as_of_time)
    if (!is.null(ag)) n_future <- max(0, n_future - 1)
    if (n_future > 0) {
      fg <- unname(full_game_pa_by_slot[as.character(slot_i)])
      fg <- if (is.na(fg)) FULL_GAME_PA_FALLBACK else fg
      n_pa <- n_pa + n_future * fg
      pa_pts <- pa_pts + n_future * fg * mean_pa
    }
  }

  ## `cap - used` is a TEAM-WIDE shared budget across all rostered SPs, not
  ## a per-pitcher allowance -- see win_prob.R's identical fix for the full
  ## explanation (this was the actual bug behind the audit table's
  ## impossible n_sp_remaining values in the 20-40 range).
  ## NOTE: live-state-today and future-later-in-week are NOT mutually
  ## exclusive for SP or RP -- see win_prob.R's identical fix for the full
  ## explanation (an earlier if/else version silently dropped a pitcher's
  ## entire remaining-week future credit while he was live today).
  budget_left <- max(0, cap - used)
  for (pid in my_players$mlbam_id[my_players$role == 'SP']) {
    ag <- active_game_as_of(pid, as_of_time)
    st <- if (!is.null(ag)) last_state_as_of(pitcher_state_by_player_day, pid, ag$game_date[1], as_of_time) else NULL
    if (!is.null(ag)) {
      if (is.null(st)) st <- list('outs_so_far' = 0, 'er_so_far' = 0, 'pitch_count' = 0, 'base_state' = 'empty')
      n_sp <- n_sp + 1
      ob <- min(floor(st$outs_so_far[1] / 3) * 3, rest_of_start_max_bucket)
      base_mean <- unname(rest_of_start_mean_vec[as.character(ob)])
      bonus <- starter_bonus_mean_var(st$outs_so_far[1], st$er_so_far[1], st$pitch_count[1], st$base_state[1])
      sp_pts <- sp_pts + base_mean + bonus$mean
    }
    if (budget_left > 0) {
      n_future <- remaining_future_games(pid, as_of_time)
      if (!is.null(ag)) n_future <- max(0, n_future - 1)
      proj_starts <- min(n_future, budget_left)
      if (proj_starts > 0) {
        n_sp <- n_sp + proj_starts
        fut <- future_start_bonus_mean_var()
        sp_pts <- sp_pts + proj_starts * (sp_mean_base + fut$mean)
        budget_left <- budget_left - proj_starts
      }
    }
  }

  for (pid in my_players$mlbam_id[my_players$role == 'RP']) {
    ag <- active_game_as_of(pid, as_of_time)
    st <- if (!is.null(ag)) last_state_as_of(pitcher_state_by_player_day, pid, ag$game_date[1], as_of_time) else NULL
    if (!is.null(st)) {
      n_rp <- n_rp + 1
      frac_left <- max(0, 1 - st$outs_so_far[1] / mean_outs_rp)
      rem_mean <- rp_mean_base * frac_left
      ec <- reliever_entry_by_game_player[[paste(st$game_id[1], pid)]]
      bonus <- if (!is.null(ec)) {
        reliever_bonus_mean_var(ec$entry_inning[1], ec$entry_margin[1], ec$entry_outs[1], ec$entry_base_state[1],
                                 st$outs_so_far[1], st$er_so_far[1], st$base_state[1])
      } else list('mean' = 0, 'var' = 0)
      rp_pts <- rp_pts + rem_mean + bonus$mean
    }
    n_future <- remaining_future_games(pid, as_of_time)
    if (!is.null(ag)) n_future <- max(0, n_future - 1)
    if (n_future > 0) {
      rate <- unname(rp_rate_by_player[as.character(pid)])
      if (is.na(rate)) rate <- league_rp_rate
      exp_apps <- n_future * rate
      n_rp <- n_rp + exp_apps
      fut <- future_relief_bonus_mean_var()
      rp_pts <- rp_pts + exp_apps * (rp_mean_base + fut$mean)
    }
  }

  list('n_pa' = n_pa, 'pa_pts' = pa_pts, 'n_sp' = n_sp, 'sp_pts' = sp_pts, 'n_rp' = n_rp, 'rp_pts' = rp_pts)
}

### --- walk the timeline, recording the full audit row per event ----------------
n_events <- nrow(events_this)
realized <- c(0, 0); names(realized) <- as.character(team_ids)
out <- vector('list', n_events)

for (i in seq_len(n_events)) {
  ev <- events_this[i, ]
  tid <- as.character(ev$team_id)
  current_day <- ev$game_date
  realized[[tid]] <- ev$running_team_total

  used_a <- starts_used_as_of(starts_ts_a, ev$end_time)
  used_b <- starts_used_as_of(starts_ts_b, ev$end_time)

  aud_a <- audit_team(team_a, current_day, ev$end_time, used_a)
  aud_b <- audit_team(team_b, current_day, ev$end_time, used_b)

  out[[i]] <- bind_rows(
    tibble('end_time' = ev$end_time, 'event' = ev$event, 'driving_team_id' = ev$team_id,
           'team_id' = team_a, 'realized_score' = realized[[as.character(team_a)]],
           'n_pa_remaining' = aud_a$n_pa, 'n_sp_remaining' = aud_a$n_sp, 'n_rp_remaining' = aud_a$n_rp,
           'pa_points' = aud_a$pa_pts, 'sp_points' = aud_a$sp_pts, 'rp_points' = aud_a$rp_pts,
           'mu_remaining' = aud_a$pa_pts + aud_a$sp_pts + aud_a$rp_pts,
           'projected_ending_score' = realized[[as.character(team_a)]] + aud_a$pa_pts + aud_a$sp_pts + aud_a$rp_pts),
    tibble('end_time' = ev$end_time, 'event' = ev$event, 'driving_team_id' = ev$team_id,
           'team_id' = team_b, 'realized_score' = realized[[as.character(team_b)]],
           'n_pa_remaining' = aud_b$n_pa, 'n_sp_remaining' = aud_b$n_sp, 'n_rp_remaining' = aud_b$n_rp,
           'pa_points' = aud_b$pa_pts, 'sp_points' = aud_b$sp_pts, 'rp_points' = aud_b$rp_pts,
           'mu_remaining' = aud_b$pa_pts + aud_b$sp_pts + aud_b$rp_pts,
           'projected_ending_score' = realized[[as.character(team_b)]] + aud_b$pa_pts + aud_b$sp_pts + aud_b$rp_pts))
}

audit <- bind_rows(out)
out_path <- here(glue('real_time_probability/data/audit_matchup{mid}_{fantasy_game_id}.csv'))
write_csv(audit, out_path)
message(glue('wrote {nrow(audit)} rows to {out_path}'))

## flag any single-step jump in projected_ending_score > 10 points for a team
audit_a <- audit %>% filter(team_id == team_a) %>% arrange(end_time) %>%
  mutate('delta' = projected_ending_score - lag(projected_ending_score))
audit_b <- audit %>% filter(team_id == team_b) %>% arrange(end_time) %>%
  mutate('delta' = projected_ending_score - lag(projected_ending_score))
big_jumps <- bind_rows(audit_a, audit_b) %>% filter(abs(delta) > 10) %>% arrange(desc(abs(delta)))
message(glue('\n{nrow(big_jumps)} single-step jumps > 10 points in projected_ending_score:'))
print(big_jumps %>% select(end_time, event, driving_team_id, team_id, delta, n_pa_remaining, n_sp_remaining, n_rp_remaining,
                           pa_points, sp_points, rp_points, projected_ending_score) %>% as.data.frame())
