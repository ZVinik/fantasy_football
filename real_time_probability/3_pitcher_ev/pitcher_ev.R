### Stage 3: in-progress pitcher EV. For a STARTER, live contribution =
### realized points (Stage 1/2 stat weights) + 5*P(QS|state) + 5*P(CG-bonus|
### state) + 5*P(SHO|state), using the models fit by fit_qs_cg_models.R.
### No-hitter/perfect game bonuses are not modeled (6 and 1 example
### respectively across 2023-2025 -- too sparse to estimate meaningfully;
### left out of EV rather than guessed at).
###
### State is (outs, er, pitch_count, base_state) -- base_state was added
### after noticing (outs=18, er=3, pitch_count=100) with the bases loaded is
### a materially different QS risk than the same state with the bases empty,
### since the very next play can retroactively push ER past 3 with runners
### on but can't with the bases empty (see fit_qs_cg_models.R).
###
### Bulk-guy/opener routing (see README, expected_bulk_guy_points() below): a
### relief appearance (mlb_gs == 0) is scored dynamically -- reliever-style
### save/hold/blown-save EV while outs < 12, then the SAME starter-style
### QS/CG/SHO EV as a true starter once outs crosses the relief_start
### threshold used in Stage 2 (outs >= 12), mirroring the Javier Rule's own
### definition of when a bulk reliever's line counts as start-shaped.
###
### Run: Rscript real_time_probability/3_pitcher_ev/pitcher_ev.R
###   (this file defines expected_pitcher_points(); the block at the bottom
###   is a smoke-test example, not a batch job -- Stage 4 will call the
###   function directly per live game state)
suppressMessages({
  library(tidyverse)
  library(mgcv)   # QS model is a bam()/GAM; its predict method lives here
  library(nnet)   # reliever outcome model is a multinom(); its predict method lives here
})
library(here)
library(glue)

data_dir <- here('real_time_probability/data')

qs_model <- readRDS(file.path(data_dir, 'qs_model.rds'))
cg_bonus_model <- readRDS(file.path(data_dir, 'cg_bonus_model.rds'))
sho_model <- readRDS(file.path(data_dir, 'sho_model.rds'))
reliever_outcome_model <- readRDS(file.path(data_dir, 'reliever_outcome_model.rds'))
scoring <- read_csv(file.path(data_dir, 'scoring_rules.csv'), show_col_types = FALSE)
weights <- scoring %>% filter(unit == 'per_occurrence') %>% select(stat, points)

## base_state factor levels, taken from the fitted QS model so predict() never
## sees an unknown level. Both models share the same set (all 8 occupancy
## combinations appear in the training data).
base_state_levels <- levels(qs_model$model$base_state)

## base_state encoding must match build_starter_state_stream.R exactly:
## "empty" for bases empty (never a literal "" -- write_csv/read_csv round-
## trips a genuinely-empty string as a blank CSV line that vroom silently
## drops as skippable, confirmed directly -- see that script's header note),
## "1"/"2"/"3" for a single occupied base, "1_2"/"1_3"/"2_3"/"1_2_3" for
## multiple, built from which of on_1b/on_2b/on_3b are non-NA.
base_state_from_runners <- function(on_1b, on_2b, on_3b) {
  raw <- paste(if (!is.na(on_1b)) '1' else '', if (!is.na(on_2b)) '2' else '',
               if (!is.na(on_3b)) '3' else '', sep = '_')
  raw <- gsub('^_+|_+$', '', raw)
  raw <- gsub('_+', '_', raw)
  if (raw == '') 'empty' else raw
}

## QS and CG-bonus are both fitted models (a GAM and a GLM -- see
## fit_qs_cg_models.R), so prediction is a single predict() call that
## extrapolates smoothly to any state, with no empirical-grid missing-cell
## fallback to maintain. base_state must be a factor with the training levels
## or predict() errors.
p_qs <- function(outs, er, pitch_count, base_state) {
  nd <- tibble(outs = outs, er = er, pitch_count = pitch_count,
               base_state = factor(base_state, levels = base_state_levels))
  as.numeric(predict(qs_model, newdata = nd, type = 'response'))
}

p_cg_bonus <- function(outs, er, pitch_count, base_state) {
  nd <- tibble(outs = outs, er = er, pitch_count = pitch_count,
               base_state = factor(base_state, levels = base_state_levels))
  as.numeric(predict(cg_bonus_model, newdata = nd, type = 'response'))
}

## a shutout requires 0 runs, so any earned run already makes it impossible.
## The GLM's er slope drives P(SHO) toward 0 as er rises, but hard-zero it at
## er > 0 to guarantee an exact 0 rather than trusting a small extrapolated
## tail (er is only a proxy for runs here -- an unearned run also kills a
## shutout, but a starter still in the game with 0 ER and only unearned runs
## allowed is vanishingly rare, and pitcher_ev's caller carries realized
## points that already reflect any such runs; er==0 is the practical gate).
p_sho <- function(outs, er, pitch_count, base_state) {
  if (er > 0) return(0)
  nd <- tibble(outs = outs, er = er, pitch_count = pitch_count,
               base_state = factor(base_state, levels = base_state_levels))
  as.numeric(predict(sho_model, newdata = nd, type = 'response'))
}

### --- reliever save/hold/blown-save EV --------------------------------------
## Two-stage design (see fit_reliever_outcome_model.R for the full rationale
## and validation): a deterministic save-SITUATION gate (MLB Rule 9.19(d)'s
## entry conditions), then a fitted 4-class model (save/hold/blown_save/
## no_decision) only for situation-gated entries. An appearance that was
## never in a save situation at entry gets EV 0 for this whole block --
## the gate itself, not a model, decides that, since it's ~99% deterministic
## from entry context and fitting it would just dilute the real signal.
reliever_outcome_levels <- reliever_outcome_model$lev

runners_on_from_base_state <- function(base_state) {
  if (base_state == 'empty') return(0)
  lengths(regmatches(base_state, gregexpr('[123]', base_state)))
}

## MLB Rule 9.19(d) entry conditions only (the duration-based "pitches >= 3
## innings" clause can't be evaluated from entry state alone -- see
## build_reliever_state_stream.R's header for validation: 99.1% coverage of
## real save/hold/blown_save appearances without it).
is_save_situation <- function(entry_margin, entry_base_state) {
  runners_on <- runners_on_from_base_state(entry_base_state)
  (entry_margin >= 1 & entry_margin <= 3) |
    (entry_margin >= 1 & entry_margin <= runners_on + 2)
}

#' P(save), P(hold), P(blown_save), P(no_decision) for a reliever currently
#' in a save situation, at his live state since entry.
#' @param entry_inning, entry_margin, entry_outs, entry_base_state fixed at
#'   entry (see build_entry_context.R / pitcher_entry_context_<season>.csv)
#' @param outs_since_entry, runs_since_entry, base_state live state accrued
#'   since entry (runs_since_entry: runs scored while THIS pitcher was
#'   actually on the mound -- NOT the box score's runs/er, which use
#'   responsiblePitcher and can charge a DIFFERENT pitcher for the same run;
#'   see build_reliever_state_stream.R's header for the real, user-verified
#'   example (Jake Diekman) that motivated this distinction)
p_reliever_outcome <- function(entry_inning, entry_margin, entry_outs, entry_base_state,
                                outs_since_entry, runs_since_entry, base_state) {
  ## HARD LOCK: once a 9th-inning-or-later reliever has allowed enough runs
  ## to erase his entry margin, the blown save is already certain -- MLB
  ## credits it the instant the tying/go-ahead run scores, and there's no
  ## more game left for HIS team to bat and re-establish a lead for him to
  ## protect. Confirmed directly against 3 seasons of data: entry_inning>=9
  ## with (entry_margin - runs_since_entry) <= 0 is blown_save in 592/592
  ## (100%) of historical cases -- no exceptions. The fitted model alone
  ## puts this at ~96%, not 100%, because it also sees genuinely-recoverable
  ## cases from EARLIER relievers (entry_inning<=8) whose own team can keep
  ## batting and pad the lead again while they're still pitching -- those
  ## make the same "margin erased" state NOT a lock (only 85% blown_save,
  ## with real hold/save/no_decision outcomes mixed in). This override
  ## mirrors p_sho()'s er>0 hard-zero for the same reason: a known rule-based
  ## boundary that a model fit on a blended population can't perfectly
  ## reproduce for the specific slice where it IS deterministic.
  if (entry_inning >= 9 && (entry_margin - runs_since_entry) <= 0) {
    return(setNames(c(0, 0, 0, 1), c('no_decision', 'save', 'hold', 'blown_save')))
  }
  nd <- tibble(entry_inning = entry_inning, entry_margin = entry_margin, entry_outs = entry_outs,
               entry_base_state = factor(entry_base_state, levels = base_state_levels),
               outs_since_entry = outs_since_entry, runs_since_entry = runs_since_entry,
               base_state = factor(base_state, levels = base_state_levels))
  probs <- as.numeric(predict(reliever_outcome_model, newdata = nd, type = 'probs'))
  setNames(probs, reliever_outcome_levels)
}

#' Expected reliever points from save/hold/blown-save, at a given live state.
#' Returns 0 if the entry wasn't a save situation at all (the gate, not the
#' model, makes that call). still_active/final_outcome mirror
#' expected_pitcher_points()'s starter logic: once the reliever leaves the
#' game, the outcome is already locked to its realized value.
expected_reliever_bonus <- function(entry_inning, entry_margin, entry_outs, entry_base_state,
                                     outs_since_entry, runs_since_entry, base_state,
                                     still_active, final_outcome = NA) {
  if (!is_save_situation(entry_margin, entry_base_state)) return(0)
  if (!still_active) {
    return(switch(final_outcome, 'save' = 3, 'hold' = 2, 'blown_save' = -2, 0))
  }
  p <- p_reliever_outcome(entry_inning, entry_margin, entry_outs, entry_base_state,
                          outs_since_entry, runs_since_entry, base_state)
  3 * p['save'] + 2 * p['hold'] - 2 * p['blown_save']
}

#' Expected pitcher points for a starter (or bulk-guy relief appearance past
#' the relief_start threshold) at a given live state.
#'
#' @param realized_points current realized points already accrued (Stage 1/2
#'   per-occurrence stats: outs, hits_allowed, er, bb_allowed, k_pit, etc.)
#' @param outs, er, pitch_count, base_state current state for this appearance
#'   (base_state: "empty", "1", "2", "3", "1_2", "1_3", "2_3", or "1_2_3" --
#'   see base_state_from_runners() above to build it from on_1b/on_2b/on_3b)
#' @param still_active TRUE if this pitcher is still the active pitcher as of
#'   the latest game moment (i.e. hasn't been removed yet). Once FALSE, the
#'   QS/CG-bonus outcome is already locked to its REALIZED value -- this is a
#'   property of "is he still pitching," which the state alone cannot express
#'   (see fit_qs_cg_models.R's validation notes: many non-QS starters are
#'   pulled at states, like outs=15/er=2, that are genuinely ambiguous while
#'   still in progress -- the grid is correctly uncertain there, and only the
#'   external "he's out of the game" signal resolves it).
#' @param final_qs, final_cg_bonus, final_sho the REALIZED 0/1 outcome,
#'   required when still_active is FALSE (ignored otherwise)
expected_pitcher_points <- function(realized_points, outs, er, pitch_count, base_state,
                                     still_active, final_qs = NA, final_cg_bonus = NA,
                                     final_sho = NA) {
  if (still_active) {
    ev_qs <- 5 * p_qs(outs, er, pitch_count, base_state)
    ev_cg <- 5 * p_cg_bonus(outs, er, pitch_count, base_state)
    ev_sho <- 5 * p_sho(outs, er, pitch_count, base_state)
  } else {
    ev_qs <- 5 * as.numeric(final_qs)
    ev_cg <- 5 * as.numeric(final_cg_bonus)
    ev_sho <- 5 * as.numeric(final_sho)
  }
  realized_points + ev_qs + ev_cg + ev_sho
}

### --- bulk-guy/opener routing ------------------------------------------------
## A `mlb_gs == 0` appearance can turn into EITHER a save-context relief
## outing OR a de facto start (the Christian Javier rule: >=18 outs/<=3 ER
## still earns the +5 QS bonus even though ESPN's own gamesStarted stays 0 --
## see build_timeline.R's javier_bonus and README's "Bulk guys/openers force
## a per-appearance EV-formula routing decision" section). Which formula
## applies isn't knowable at entry -- a fireman who happens to pitch the 1st
## can't be told apart from a true opener until the appearance itself plays
## out -- so route dynamically on LIVE state as it progresses: start on the
## reliever-style save/hold/blown-save formula, then switch permanently to
## the starter-style QS/CG/SHO formula once outs crosses 12, the same bound
## Stage 2 already uses for relief_start detection.
##
## Known simplification: build_timeline.R's real bonus_points SUMS
## save/hold/blown_save with qs/cg/sho/javier (not mutually exclusive), and a
## real mlb_gs==0 appearance can occasionally earn both in the same outing --
## confirmed against 2023 data: 10 appearances are mlb_gs==0, cross
## outs>=12, AND earned a real save/hold (e.g. Tyler Wells, game 718726: 15
## outs, credited a hold). This function ignores that overlap and drops
## reliever EV once outs>=12 -- deliberately left simple since the overlap is
## sparse (10 of 217 outs>=12 bulk-guy appearances in a full season).
expected_bulk_guy_points <- function(realized_points, outs, er, pitch_count, base_state,
                                      entry_inning, entry_margin, entry_outs, entry_base_state,
                                      outs_since_entry, runs_since_entry,
                                      still_active, final_qs = NA, final_cg_bonus = NA,
                                      final_sho = NA, final_reliever_outcome = NA) {
  if (outs >= 12) {
    return(expected_pitcher_points(realized_points, outs, er, pitch_count, base_state,
                                    still_active, final_qs, final_cg_bonus, final_sho))
  }
  bonus <- expected_reliever_bonus(entry_inning, entry_margin, entry_outs, entry_base_state,
                                    outs_since_entry, runs_since_entry, base_state,
                                    still_active, final_reliever_outcome)
  realized_points + bonus
}

## --- smoke test -------------------------------------------------------------
if (sys.nframe() == 0) {
  cat('example: starter at 18 outs, 3 er, 100 pitches, bases loaded, still pitching:\n')
  cat('  P(QS) =', round(p_qs(18, 3, 100, '1_2_3'), 3), '\n')
  cat('example: same state, bases empty:\n')
  cat('  P(QS) =', round(p_qs(18, 3, 100, 'empty'), 3), '\n')
  cat('  (this is the point of base_state -- QS is already technically met at 18/3,',
      'but bases loaded means the very next play can still undo it)\n\n')

  cat('example: same pitcher, now removed, ended with a real QS (18 outs, 3 er):\n')
  cat('  EV on top of realized points:',
      round(5 * 1 + 5 * 0, 2), '(locked to realized outcome, no model lookup)\n\n')

  cat('example: a HR pushing 3 er -> 4 er at outs=15, bases empty (the classic "craters P(QS)" case):\n')
  cat('  P(QS) at (15, 3, empty):', round(p_qs(15, 3, 85, 'empty'), 3), '\n')
  cat('  P(QS) at (15, 4, empty):', round(p_qs(15, 4, 85, 'empty'), 3), '\n')
  cat('  EV swing from that one play:',
      round(5 * (p_qs(15, 4, 85, 'empty') - p_qs(15, 3, 85, 'empty')), 2), 'points\n\n')

  cat('example: SHO -- a starter cruising at 24 outs, 0 er, 85 pitches, bases empty:\n')
  cat('  P(SHO) =', round(p_sho(24, 0, 85, 'empty'), 3),
      '| P(CG-bonus) =', round(p_cg_bonus(24, 0, 85, 'empty'), 3), '\n')
  cat('  the first earned run kills the shutout entirely -- P(SHO) at (24, 1, 85):',
      round(p_sho(24, 1, 85, 'empty'), 3), '(hard-zeroed once er > 0)\n\n')

  cat('example: reliever entering the 9th up 2, bases empty, still 0 outs/0 runs since entry:\n')
  ev1 <- expected_reliever_bonus(9, 2, 0, 'empty', 0, 0, 'empty', still_active = TRUE)
  cat('  bonus EV =', round(ev1, 2), 'points\n\n')

  cat('example: same reliever now, having allowed 2 runs (blown the lead, margin gone):\n')
  ev2 <- expected_reliever_bonus(9, 2, 0, 'empty', 1, 2, 'empty', still_active = TRUE)
  cat('  bonus EV =', round(ev2, 2),
      'points (blown save is fully LOCKED -- 9th inning, margin already erased,',
      'no more of his own team\'s at-bats can restore it; confirmed 592/592 in real data)\n\n')

  cat('example: a reliever entering trailing (not a save situation at all):\n')
  ev3 <- expected_reliever_bonus(8, -1, 0, 'empty', 0, 0, 'empty', still_active = TRUE)
  cat('  bonus EV =', round(ev3, 2), '(0, gated out entirely -- not a save situation)\n\n')

  cat('example: bulk guy/opener routing -- an opener (mlb_gs=0) 9 outs into the game,\n',
      'up 2 (not a save situation, so reliever-side EV is 0 -- outs<12, still reliever formula):\n', sep = '')
  ev4 <- expected_bulk_guy_points(0, outs = 9, er = 0, pitch_count = 60, base_state = 'empty',
                                   entry_inning = 1, entry_margin = 0, entry_outs = 0,
                                   entry_base_state = 'empty', outs_since_entry = 9,
                                   runs_since_entry = 0, still_active = TRUE)
  cat('  total EV =', round(ev4, 2), '\n\n')

  cat('example: same pitcher, now at 15 outs (crossed the 12-out threshold --\n',
      'switched to the starter-style QS/CG/SHO formula, bases loaded, 2 er):\n', sep = '')
  ev5 <- expected_bulk_guy_points(0, outs = 15, er = 2, pitch_count = 95, base_state = '1_2_3',
                                   entry_inning = 1, entry_margin = 0, entry_outs = 0,
                                   entry_base_state = 'empty', outs_since_entry = 15,
                                   runs_since_entry = 2, still_active = TRUE)
  cat('  total EV =', round(ev5, 2),
      '(== expected_pitcher_points() directly:',
      round(expected_pitcher_points(0, 15, 2, 95, '1_2_3', still_active = TRUE), 2), ')\n')
}
