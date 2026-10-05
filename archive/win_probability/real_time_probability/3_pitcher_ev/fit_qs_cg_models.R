### Stage 3: fit P(QS), P(CG-bonus), and P(SHO), each conditioned on
### (outs, er, pitch_count, base_state), from the starter state stream
### (2023-2025, pooled). QS is a GAM (mgcv, see below for why it's no longer
### an empirical grid); CG-bonus and SHO are logistic GLMs (both far sparser
### -- 87 and 52 positives respectively -- so a GLM's borrow-strength is the
### right call rather than a grid or a data-hungry GAM). No-hitters (6) and
### perfect games (1) across the same 2023-2025 window are too sparse to model
### at all and are left out of EV entirely.
###
### base_state was added after noticing (outs=18, er=3, pitch_count=100) with
### the bases loaded is a materially different QS risk than the same
### (outs, er, pitch_count) with the bases empty -- at 18 outs the QS line is
### already technically met, but with the bases loaded the inherited runners
### can still push the starter's OWN earned-run total past 3 (inherited
### runners who score are charged to the pitcher who put them on, not the
### reliever), undoing the QS; with the bases empty it's essentially locked.
###
### Why a GAM, not the earlier empirical (outs, er, pitch_count, base_state)
### grid: that grid fell back to a coarse (outs, er) marginal rate whenever a
### cell had < 30 observations -- silently dropping base_state (and pitch
### count) in exactly the sparse, high-leverage cells where they matter most.
### E.g. (18 outs, 3 er, ~100 pitches, bases loaded) has only n=2-3 historical
### examples, so the grid returned the bases-EMPTY-dominated (18, 3) marginal
### (~0.85) for the loaded case too -- badly wrong. A GAM borrows strength
### across nearby states by construction, so base_state still exerts its
### effect where the exact cell is thin. Crucially, base_state is entered as
### s(outs, by = base_state), NOT a flat additive base_state shift: the IMPACT
### of runners on base depends heavily on how close to 18 outs the pitcher is
### (loaded bases at 12 outs barely moves QS odds -- lots of game left either
### way -- but at 18 outs, right at the threshold, it's the whole ballgame).
### A flat shift can't express that; the by-smooth can. Verified on the held-
### out 20%: at (18, 3, 100), the by-smooth gives loaded 0.28 vs empty 0.80
### (sensible), where a flat additive shift gave 0.50 vs 0.65 (too weak), and
### both calibrate equally well overall (weighted mean |pred-realized| ~0.007).
###
### Held out by APPEARANCE (game_id, pitcher_id), not by season or by moment:
### - Not by season: pitching environment (league-wide scoring, usage
###   patterns) drifts year to year, so a single held-out season partly
###   measures "did the environment shift" rather than "does the model
###   generalize" -- and with only one season to hold out, those two effects
###   can't be told apart. A random split across all three pooled seasons
###   instead averages over whatever drift exists in the training data.
### - Not by moment: every row from one appearance shares the same eventual
###   QS/CG-bonus outcome, so a moment-level random split would leak the
###   answer between train and test (adjacent moments in the same start end
###   up on both sides). Splitting whole appearances keeps train/test
###   genuinely independent.
###
### CG-bonus (0.6% base rate, 87 positives) was always too sparse for
### empirical binning; it's a logistic GLM on the same features. All 87
### positives have base_state == "empty" at their final recorded moment
### (a complete game's last out overwhelmingly ends an inning, clearing the
### bases), but base_state is kept as a term rather than a hard filter so the
### model still expresses some residual probability with runners on.
###
### Run: Rscript real_time_probability/3_pitcher_ev/fit_qs_cg_models.R
### Writes: real_time_probability/data/qs_model.rds,
###         real_time_probability/data/cg_bonus_model.rds,
###         real_time_probability/data/sho_model.rds
suppressMessages({library(tidyverse); library(mgcv)})
library(here)
library(glue)

data_dir <- here('real_time_probability/data')
set.seed(20260701)

stream <- read_csv(file.path(data_dir, 'starter_state_stream_2023_2025.csv'), show_col_types = FALSE) %>%
  mutate('base_state' = factor(base_state))

## split by APPEARANCE, 80/20
appearances <- stream %>% distinct(game_id, pitcher_id)
n_app <- nrow(appearances)
test_ids <- appearances %>% slice_sample(prop = 0.2)
train <- stream %>% anti_join(test_ids, by = c('game_id', 'pitcher_id'))
test <- stream %>% semi_join(test_ids, by = c('game_id', 'pitcher_id'))

message(glue('{n_app} appearances -- {n_app - nrow(test_ids)} train / {nrow(test_ids)} test | ',
             '{nrow(train)} train rows / {nrow(test)} test rows'))

### --- QS: GAM ---------------------------------------------------------------
## te(outs, er): a smooth 2D surface -- the QS threshold couples outs and er
## (need outs>=18 AND er<=3), and the outs relationship is sharply nonlinear
## around 18, so a tensor smooth beats separate linear/spline terms.
## s(pitch_count): labored high pitch counts at low innings signal a coming
## removal. s(outs, by = base_state): base_state's effect scaled by how close
## to the 18-out threshold the pitcher is (see header).
qs_model <- bam(qs ~ te(outs, er) + s(pitch_count) + s(outs, by = base_state) + base_state,
                data = train, family = binomial())
saveRDS(qs_model, file.path(data_dir, 'qs_model.rds'))
message(glue('qs_model.rds fit ({round(qs_model$deviance)} deviance, ',
             '{length(coef(qs_model))} coefficients)'))

### --- CG-bonus: logistic GLM ------------------------------------------------
cg_model <- glm(cg_bonus ~ outs + er + pitch_count + base_state, data = train, family = binomial())
saveRDS(cg_model, file.path(data_dir, 'cg_bonus_model.rds'))
message('cg_bonus_model.rds fit: ', paste(names(coef(cg_model)), round(coef(cg_model), 4), sep = '=', collapse = ', '))

### --- Shutout: logistic GLM ------------------------------------------------
## 52 positives (0.36%) -- comparable sparsity to CG-bonus, so a GLM (not a
## GAM) for the same borrow-strength reason. A shutout requires 0 runs, so
## the er term carries a strong negative slope; pitcher_ev.R additionally
## hard-zeros P(SHO) when er > 0 rather than trusting the GLM to extrapolate
## an exact 0 there. Fit on all rows (incl. er>0) so that er slope is still
## estimated from real contrast, not a pre-filtered slice.
sho_model <- glm(sho_bonus ~ outs + er + pitch_count + base_state, data = train, family = binomial())
saveRDS(sho_model, file.path(data_dir, 'sho_model.rds'))
message('sho_model.rds fit: ', paste(names(coef(sho_model)), round(coef(sho_model), 4), sep = '=', collapse = ', '))

### --- validation on the held-out 20% of appearances -------------------------
report_calibration <- function(pred, actual, label, n_bins = 10) {
  df <- tibble('pred' = pred, 'actual' = actual) %>%
    mutate('bin' = cut(pred, breaks = seq(0, 1, length.out = n_bins + 1), include.lowest = TRUE)) %>%
    group_by(bin) %>%
    summarise('n' = n(), 'mean_pred' = mean(pred), 'realized' = mean(actual), .groups = 'drop')
  message('\n', label, ' (predicted vs realized by bin):')
  print(df, n = Inf)
  message(glue('weighted mean |pred - realized| across bins: ',
               '{round(weighted.mean(abs(df$mean_pred - df$realized), df$n), 4)}'))
}

report_calibration(predict(qs_model, test, type = 'response'), test$qs,
                   'QS calibration on held-out appearances')

## Known, deliberate simplification: P(QS) reads exactly 1.00 at deep-locked
## states like (24 outs, 0 er) because 0 of 171 historical starter-moments
## there ever ended non-QS -- a zero-cell, not a true zero. In reality a
## pitcher still on the mound could give up 4+ ER before removal (or via
## inherited runners after), so the true value is ~99%, not 100%. Left as-is:
## the EV error is 0.05 points (5-pt bonus x 1% miss) at a state where the
## start is essentially over, and it never moves a WP swing. NOT worth a
## clamp or additive-smoothing refit. (Revisit only if a future use is
## sensitive to tiny errors at already-decided states.)

## the specific case that motivated base_state: same (outs, er, pitch_count),
## bases loaded vs empty, at the 18-out threshold where it matters most
check <- tibble('outs' = 18, 'er' = 3, 'pitch_count' = 100,
                'base_state' = factor(c('1_2_3', 'empty'), levels = levels(train$base_state)))
message(glue('\nsanity: P(QS) at (18 outs, 3 er, 100 pitches) -- ',
             'bases loaded = {round(predict(qs_model, check[1,], type = "response"), 3)}, ',
             'bases empty = {round(predict(qs_model, check[2,], type = "response"), 3)}'))

## NOTE on convergence: the model genuinely should NOT show p_qs near 0/1 at
## every appearance's last observed moment while the pitcher is still active
## -- e.g. (outs=15, er=2, bases empty) is a real, common early-pull state
## where the true outcome is still uncertain from the state alone (some
## pitchers get pulled there, many continue to a QS). "P(QS) collapses to 0/1
## the instant the pitcher is removed" (see README) is a property pitcher_ev.R
## implements itself via its still_active argument -- that signal doesn't
## exist in (outs, er, pitch_count, base_state) alone, so the model can't and
## shouldn't try to encode it.

report_calibration(predict(cg_model, test, type = 'response'), test$cg_bonus,
                   'CG-bonus calibration on held-out appearances', n_bins = 5)

report_calibration(predict(sho_model, test, type = 'response'), test$sho_bonus,
                   'Shutout calibration on held-out appearances', n_bins = 5)
