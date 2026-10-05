src <- readLines('real_time_probability/4_win_prob/win_prob.R')
commandArgs <- function(trailingOnly = TRUE) c('2026')
cut_idx <- grep('^pairings <-', src)
eval(parse(text = src[1:(cut_idx - 1)]), envir = globalenv())

mid <- 12; fantasy_game_id <- 69
sp_range <- df_start %>% filter(matchup_id == mid)
cap <- sp_range$start_cap
pairing <- schedule_fantasy %>% filter(matchup_id == mid, game_id == fantasy_game_id)
team_ids <- c(pairing$home_team_id[1], pairing$away_team_id[1])
matchup_start_date <- as.character(season_opening_day + sp_range$start_period[1] - 1)
matchup_end_date <- as.character(season_opening_day + sp_range$end_period[1] - 1)

roster <- daily %>% filter(matchup_id == mid, team_id %in% team_ids, in_lineup) %>%
  select(espn_id = player_id, team_id, scoring_period_id, pitcher, batter, start, lineup_id) %>%
  inner_join(
    timeline %>% distinct(game_date) %>%
      mutate('scoring_period_id' = as.integer(as.Date(game_date) - as.Date(matchup_start_date)) + sp_range$start_period),
    by = 'scoring_period_id') %>%
  inner_join(crosswalk, by = 'espn_id') %>%
  distinct(mlbam_id, team_id, game_date, pitcher, batter, start, lineup_id)

player_team <- roster %>% distinct(mlbam_id, team_id)
player_role <- roster %>%
  mutate('role' = case_when(batter ~ 'batter', pitcher & lineup_id == 14 ~ 'SP', pitcher ~ 'RP', TRUE ~ NA_character_)) %>%
  filter(!is.na(role)) %>% count(mlbam_id, role) %>% group_by(mlbam_id) %>%
  slice_max(n, n = 1, with_ties = FALSE) %>% ungroup() %>% select(mlbam_id, role)
players <- player_team %>% inner_join(player_role, by = 'mlbam_id')
team4 <- players %>% filter(team_id == 4, role == 'batter') %>% pull(mlbam_id)

bat_dist <- prod_bat_player %>% select(mlbam_id, modal_slot, shrunk_mean_pts, shrunk_var_pts)
rostered_dates <- roster %>% distinct(mlbam_id, game_date)

as_of_date <- '2026-06-18'
t1 <- as.POSIXct('2026-06-18 17:36:50', tz = 'UTC')  ## just before the jump (approx)
t2 <- as.POSIXct('2026-06-18 17:48:57', tz = 'UTC')  ## at the jump

for (pid in team4) {
  key <- paste(pid, as_of_date)
  st_stream <- batter_state_by_player_day[[key]]
  if (is.null(st_stream)) next
  pd <- bat_dist %>% filter(mlbam_id == pid)
  if (nrow(pd) == 0) next
  slot_i <- pd$modal_slot[1]

  get_contrib <- function(as_of_time) {
    idx <- which(st_stream$end_time <= as_of_time)
    if (length(idx) == 0) return(NA)
    row <- st_stream[max(idx), ]
    rk <- paste(row$inning_bucket[1], row$half[1], row$outs_before[1], slot_i)
    exp_pa <- unname(remaining_pa_by_key[rk])
    list(row=row, exp_pa=exp_pa)
  }
  r1 <- get_contrib(t1); r2 <- get_contrib(t2)
  c1 <- if (is.list(r1) && !is.na(r1$exp_pa)) r1$exp_pa * pd$shrunk_mean_pts[1] else NA
  c2 <- if (is.list(r2) && !is.na(r2$exp_pa)) r2$exp_pa * pd$shrunk_mean_pts[1] else NA
  if (!identical(c1, c2)) {
    cat(sprintf('pid=%s slot=%s: t1_contrib=%s t2_contrib=%s\n', pid, slot_i, round(c1,2), round(c2,2)))
    if (is.list(r1)) cat('  t1 row:', as.character(r1$row$end_time), 'inning', r1$row$inning_bucket, r1$row$half, 'outs_before', r1$row$outs_before, 'exp_pa', r1$exp_pa, '\n')
    if (is.list(r2)) cat('  t2 row:', as.character(r2$row$end_time), 'inning', r2$row$inning_bucket, r2$row$half, 'outs_before', r2$row$outs_before, 'exp_pa', r2$exp_pa, '\n')
  }
}
