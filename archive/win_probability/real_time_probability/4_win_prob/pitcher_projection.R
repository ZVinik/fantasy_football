### Stage 4 Component 4: wires Stage 3's pitcher bonus/save EV
### (3_pitcher_ev/pitcher_ev.R) into the win-probability engine's projection.
### Stage 3 gives a MEAN bonus EV (a probability-weighted expectation); the
### CLT engine needs a VARIANCE too, since a team's remaining production is
### modeled as Normal(sum of means, sum of variances) across independent
### player contributions. This file adds that variance layer on top of
### Stage 3's existing mean-only functions, for two contexts:
###
### (A) LIVE state (an in-progress pitcher): `starter_bonus_mean_var()` /
###     `reliever_bonus_mean_var()` -- mean+var of the REMAINING bonus EV
###     from his current live state, meant to be summed with Component 3b's
###     rest-of-start base mean+var (or the batter/RP base distributions).
### (B) PROJECTED FUTURE appearance (hasn't started yet): `future_start_
###     bonus_mean_var()` / `future_relief_bonus_mean_var()` -- mean+var of
###     a FULL projected appearance's bonus, evaluated at the expected entry
###     state (0 outs/0 ER/empty bases for a start -- every start begins
###     identically, so this is exact, not an approximation) or the
###     roster-population empirical average (for relief -- see below for why
###     that's the right choice there, not a synthesized "expected state").
###
### Variance approximation for starters: QS/CG/SHO are each treated as an
### independent Bernoulli(p, value) -- var = p*(1-p)*value^2 -- and summed.
### Not exactly independent (a CG structurally implies a QS), but consistent
### with the engine's broader "sum of independent contributions" CLT design
### documented in the Stage 4 plan; a known, deliberate simplification.
### Reliever variance is EXACT, not approximate: p_reliever_outcome() already
### returns the full 4-outcome probability vector, so Var(bonus) =
### E[bonus^2] - E[bonus]^2 is computed directly from the joint distribution.
suppressMessages(library(tidyverse))
library(here)

source(here('real_time_probability/3_pitcher_ev/pitcher_ev.R'))

### --- (A) live-state remaining bonus EV ---------------------------------------

#' Mean and variance of a starter's REMAINING bonus EV (QS+CG+SHO), from his
#' current live state. Zero once he's no longer active (still_active=FALSE) --
#' Stage 3's own expected_pitcher_points() already collapses the mean to the
#' realized 0/1 outcome in that case, and there's no more uncertainty left.
starter_bonus_mean_var <- function(outs, er, pitch_count, base_state, still_active = TRUE) {
  if (!still_active) return(list('mean' = 0, 'var' = 0))
  pq <- p_qs(outs, er, pitch_count, base_state)
  pc <- p_cg_bonus(outs, er, pitch_count, base_state)
  ps <- p_sho(outs, er, pitch_count, base_state)
  list('mean' = 5 * (pq + pc + ps),
       'var' = 25 * (pq * (1 - pq) + pc * (1 - pc) + ps * (1 - ps)))
}

#' Mean and variance of a reliever's REMAINING save/hold/blown-save bonus EV,
#' from his current live state. Zero if he was never in a save situation at
#' entry (the deterministic gate, not the model, decides that -- see Stage
#' 3's is_save_situation()) or once he's no longer active.
reliever_bonus_mean_var <- function(entry_inning, entry_margin, entry_outs, entry_base_state,
                                     outs_since_entry, runs_since_entry, base_state,
                                     still_active = TRUE) {
  if (!still_active || !is_save_situation(entry_margin, entry_base_state)) {
    return(list('mean' = 0, 'var' = 0))
  }
  p <- p_reliever_outcome(entry_inning, entry_margin, entry_outs, entry_base_state,
                          outs_since_entry, runs_since_entry, base_state)
  values <- c('no_decision' = 0, 'save' = 3, 'hold' = 2, 'blown_save' = -2)
  p <- p[names(values)]  ## align order defensively
  mean_bonus <- sum(p * values)
  var_bonus <- sum(p * values^2) - mean_bonus^2
  list('mean' = mean_bonus, 'var' = var_bonus)
}

### --- (B) projected future appearance bonus EV --------------------------------

#' Mean and variance of bonus EV for a projected FUTURE start, evaluated at
#' the expected entry state. Every real start begins at exactly (0 outs, 0
#' ER, 0 pitches, bases empty) -- unlike relievers, there's no distribution
#' of possible entry states to average over, so this is an exact evaluation
#' of Stage 3's fitted models at that one fixed state, not an approximation.
future_start_bonus_mean_var <- function() {
  starter_bonus_mean_var(outs = 0, er = 0, pitch_count = 0, base_state = 'empty')
}

### For a projected FUTURE relief appearance, there is no single "expected
### entry state" to evaluate Stage 3's live-state model at -- unlike a start,
### a future relief appearance might not even be a save situation at all
### (~46-69% of appearances never are, see below), and if it is, the entry
### inning/margin/baserunners vary enormously appearance to appearance. Stage
### 3's live-state model (p_reliever_outcome()) was built for in-progress
### accuracy at a KNOWN state, not to represent "a random future appearance."
### Instead, use the empirical, ALREADY-VALIDATED appearance-level outcome
### rates from Stage 3's own training data (reliever_state_stream_2023_2025.
### csv) directly -- the realized historical average, no model extrapolation.
###
### Filtered to the ROSTERED population (relief_slot -- see roster_
### population.R), NOT the full MLB reliever pool build_reliever_state_
### stream.R was originally built from. This matters a lot more here than
### almost anywhere else in Stage 4: confirmed directly (2023-2025), a
### rostered reliever's save-situation rate is FAR higher than a random MLB
### reliever's -- save rate 7.7% (all MLB) vs 31.2% (rostered relief-slot
### appearances only), "never a save situation" 69.1% vs 45.0%. A team's
### rostered closer/setup arms get deployed in high-leverage spots far more
### than the replacement-level relievers padding out the full MLB pool average
### -- using the unfiltered rate would have understated a generic future
### relief appearance's bonus EV by more than half (0.47 vs the rostered 1.07).
build_future_relief_bonus_rate <- function() {
  data_dir <- here('real_time_probability/data')
  seasons <- c(2023, 2024, 2025)  ## reliever_state_stream's own training window
  stream <- read_csv(file.path(data_dir, 'reliever_state_stream_2023_2025.csv'), show_col_types = FALSE)
  crosswalk <- read_csv(file.path(data_dir, 'id_crosswalk.csv'), show_col_types = FALSE) %>%
    filter(resolved) %>% select(mlbam_id, espn_id)

  pitchers_all <- map_dfr(seasons, function(season) {
    read_csv(file.path(data_dir, glue::glue('pbp_pitchers_{season}.csv')), show_col_types = FALSE,
             col_types = cols('game_date' = col_character(), .default = col_guess())) %>%
      select(game_id, mlbam_id, game_date)
  })

  build_relief_slot_pop <- function(season) {
    events <- read_csv(file.path(data_dir, glue::glue('pbp_events_{season}.csv')), show_col_types = FALSE,
                        col_types = cols('game_date' = col_character(), .default = col_guess()))
    daily <- read_csv(here(glue::glue('data/stats/{season}/daily_stats_{season}.csv')), show_col_types = FALSE)
    season_opening_day <- min(as.Date(events$game_date), na.rm = TRUE)
    sp_to_date <- tibble('scoring_period_id' = 1:max(daily$scoring_period_id)) %>%
      mutate('game_date' = as.character(season_opening_day + scoring_period_id - 1))
    daily %>% filter(in_lineup, pitcher, lineup_id == 15) %>%
      inner_join(sp_to_date, by = 'scoring_period_id') %>%
      inner_join(crosswalk, by = c('player_id' = 'espn_id')) %>%
      distinct(mlbam_id, game_date)
  }
  relief_slot_pop <- map_dfr(seasons, build_relief_slot_pop)

  app <- stream %>% distinct(game_id, pitcher_id, outcome) %>%
    inner_join(pitchers_all, by = c('game_id', 'pitcher_id' = 'mlbam_id')) %>%
    inner_join(relief_slot_pop, by = c('pitcher_id' = 'mlbam_id', 'game_date'))

  rates <- app %>% count(outcome) %>% mutate('rate' = n / sum(n))
  p <- setNames(rates$rate, rates$outcome)
  p_save <- unname(p['save']); p_hold <- unname(p['hold']); p_blown <- unname(p['blown_save'])
  p_save <- if (is.na(p_save)) 0 else p_save
  p_hold <- if (is.na(p_hold)) 0 else p_hold
  p_blown <- if (is.na(p_blown)) 0 else p_blown

  mean_bonus <- 3 * p_save + 2 * p_hold - 2 * p_blown
  ex2 <- 9 * p_save + 4 * p_hold + 4 * p_blown
  var_bonus <- ex2 - mean_bonus^2
  list('mean' = mean_bonus, 'var' = var_bonus, 'p_save' = p_save, 'p_hold' = p_hold, 'p_blown' = p_blown)
}

## Computed once at source time (fast -- a few hundred thousand rows, no
## per-call recomputation needed since win_prob.R will call this many times).
.future_relief_bonus <- build_future_relief_bonus_rate()

#' Mean and variance of bonus EV for a projected FUTURE relief appearance --
#' the roster-population empirical average (see build_future_relief_bonus_
#' rate() above for why this is the right choice, not a synthesized state).
future_relief_bonus_mean_var <- function() {
  list('mean' = .future_relief_bonus$mean, 'var' = .future_relief_bonus$var)
}

## --- smoke test -------------------------------------------------------------
if (sys.nframe() == 0) {
  cat('rostered relief-slot outcome rates used for future appearances:\n')
  cat('  P(save) =', round(.future_relief_bonus$p_save, 4),
      '| P(hold) =', round(.future_relief_bonus$p_hold, 4),
      '| P(blown_save) =', round(.future_relief_bonus$p_blown, 4), '\n\n')

  cat('example: live-state starter, 15 outs/2 ER/95 pitches, bases empty:\n')
  sb <- starter_bonus_mean_var(15, 2, 95, 'empty')
  cat('  remaining bonus EV: mean =', round(sb$mean, 3), '| var =', round(sb$var, 3), '\n\n')

  cat('example: projected FUTURE start (expected entry state):\n')
  fsb <- future_start_bonus_mean_var()
  cat('  bonus EV: mean =', round(fsb$mean, 3), '| var =', round(fsb$var, 3), '\n\n')

  cat('example: live-state reliever entering 9th up 2, bases empty, fresh:\n')
  rb <- reliever_bonus_mean_var(9, 2, 0, 'empty', 0, 0, 'empty')
  cat('  remaining bonus EV: mean =', round(rb$mean, 3), '| var =', round(rb$var, 3), '\n\n')

  cat('example: projected FUTURE relief appearance (roster-population average):\n')
  frb <- future_relief_bonus_mean_var()
  cat('  bonus EV: mean =', round(frb$mean, 3), '| var =', round(frb$var, 3), '\n')
}
