### Stage 3: fit the reliever save/hold/blown_save/no_decision outcome model,
### from reliever_state_stream_<seasons>.csv (see build_reliever_state_stream.R
### for how that training set -- and its 5-class outcome label -- is built).
###
### Two-stage design, not one flat model:
### 1. SITUATION GATE (deterministic, not fitted): MLB Rule 9.19(d)'s entry
###    conditions (lead 1-3, or tying run on base/at bat/on deck) already
###    separate "none" from everything else with ~99% coverage of real
###    save/hold/blown_save outcomes (see build_reliever_state_stream.R). No
###    model is needed or wanted for this split -- fitting one would just
###    make the model spend its effort re-deriving a known rule, and would
###    dilute the save/hold/blown_save signal by training against a class
###    ("none") that's ~69% of all reliever appearances for reasons almost
###    entirely unrelated to in-game skill/luck.
### 2. OUTCOME MODEL (this script): a 4-class multinomial logistic regression
###    (save / hold / blown_save / no_decision) fit ONLY on situation-gated
###    appearances (save_situation == TRUE at entry, i.e. outcome != "none"
###    in the stream), conditioned on entry context (fixed at entry) AND live
###    state since entry (outs recorded, runs scored while HE was pitching,
###    current baserunners) -- the live features are what let a reliever who
###    has allowed 2 runs read as heading toward a blown save right now,
###    which entry context alone can't do.
###
### Run: Rscript real_time_probability/3_pitcher_ev/fit_reliever_outcome_model.R
### Writes: real_time_probability/data/reliever_outcome_model.rds
suppressMessages({library(tidyverse); library(nnet)})
library(here)
library(glue)

data_dir <- here('real_time_probability/data')
set.seed(20260702)

stream <- read_csv(file.path(data_dir, 'reliever_state_stream_2023_2025.csv'), show_col_types = FALSE) %>%
  filter(outcome != 'none') %>%
  mutate('outcome' = factor(outcome, levels = c('no_decision', 'save', 'hold', 'blown_save')),
         'entry_half' = factor(entry_half), 'entry_base_state' = factor(entry_base_state),
         'base_state' = factor(base_state, levels = levels(factor(entry_base_state))))

## split by APPEARANCE, 80/20 -- same rationale as the starter models
## (fit_qs_cg_models.R): not by season (year-to-year usage-pattern drift),
## not by moment (leaks the eventual outcome across train/test).
appearances <- stream %>% distinct(game_id, pitcher_id)
test_ids <- appearances %>% slice_sample(prop = 0.2)
train <- stream %>% anti_join(test_ids, by = c('game_id', 'pitcher_id'))
test <- stream %>% semi_join(test_ids, by = c('game_id', 'pitcher_id'))

message(glue('{nrow(appearances)} situation-gated appearances -- ',
             '{nrow(appearances) - nrow(test_ids)} train / {nrow(test_ids)} test | ',
             '{nrow(train)} train rows / {nrow(test)} test rows'))
message('training outcome distribution: ', paste(capture.output(table(train$outcome)), collapse = ' | '))

## multinomial logistic regression: entry context (fixed) + live state (since
## entry), with two interaction terms added after directly comparing several
## candidates against the plain-additive model on held-out calibration error:
## - entry_margin:runs_since_entry -- the DANGER of a run scored depends on
##   how much cushion is left, not runs_since_entry alone (1 run given up
##   entering with a 1-run lead is nearly fatal; the same run entering with a
##   4-run lead barely matters). Biggest single improvement found
##   (weighted calibration error 0.126 -> stacked with the next term, 0.118).
## - entry_inning:outs_since_entry -- how much of the appearance is "done"
##   matters differently depending on how late in the game it started (3
##   outs recorded starting in the 7th vs starting in the 9th represent very
##   different amounts of the game clock used up).
## Two other candidates tested and NOT included: a single derived
## margin_remaining = entry_margin - runs_since_entry feature (no better than
## the interaction term, and less flexible); base_state:runs_since_entry (no
## improvement, slightly worse on some classes). No smooth/GAM terms: unlike
## QS's sharp threshold at 18 outs, save-situation outcomes don't have an
## analogous hard nonlinear boundary, and the situation-gated training set
## (14.7k appearances) is much smaller than the starter set, so a flexible
## GAM would be more overfit-prone for less benefit -- the two interaction
## terms captured the real gains a GAM's flexibility would otherwise chase.
reliever_outcome_model <- multinom(
  outcome ~ entry_inning + entry_margin + entry_outs + entry_base_state +
    outs_since_entry + runs_since_entry + entry_margin:runs_since_entry +
    entry_inning:outs_since_entry + base_state,
  data = train, trace = FALSE, maxit = 300)

saveRDS(reliever_outcome_model, file.path(data_dir, 'reliever_outcome_model.rds'))
message('reliever_outcome_model.rds fit (', length(coef(reliever_outcome_model)), ' coefficients)')

### --- validation on the held-out 20% of appearances -------------------------
pred_probs <- predict(reliever_outcome_model, newdata = test, type = 'probs')
pred_class <- predict(reliever_outcome_model, newdata = test, type = 'class')

## per-class calibration: for each outcome, bin predicted P(that outcome) and
## compare to realized rate -- same style check as the starter models
report_calibration <- function(cls, n_bins = 5) {
  p <- pred_probs[, cls]
  actual <- as.numeric(test$outcome == cls)
  df <- tibble('pred' = p, 'actual' = actual) %>%
    mutate('bin' = cut(pred, breaks = seq(0, 1, length.out = n_bins + 1), include.lowest = TRUE)) %>%
    group_by(bin) %>%
    summarise('n' = n(), 'mean_pred' = mean(pred), 'realized' = mean(actual), .groups = 'drop')
  message('\nP(', cls, ') calibration (predicted vs realized by bin):')
  print(df, n = Inf)
}
walk(c('save', 'hold', 'blown_save', 'no_decision'), report_calibration)

## overall accuracy (informational -- calibration matters more for EV, but
## useful as a sanity check the model is learning real signal, not just the
## situation-gated base rates)
acc <- mean(pred_class == test$outcome)
message(glue('\noverall 4-class accuracy on held-out appearances: {round(acc, 3)} ',
             '(vs {round(max(prop.table(table(train$outcome))), 3)} if always predicting the plurality class)'))

## sanity checks against the two motivating real examples
newcell <- tibble(
  'entry_inning' = c(8, 7), 'entry_margin' = c(2, 2), 'entry_outs' = c(0, 1),
  'entry_base_state' = factor(c('empty', '1_2_3'), levels = levels(train$entry_base_state)),
  'outs_since_entry' = c(0, 0), 'runs_since_entry' = c(0, 3),
  'base_state' = factor(c('1_2_3', 'empty'), levels = levels(train$base_state)))
sanity_pred <- predict(reliever_outcome_model, newdata = newcell, type = 'probs')
message('\nsanity: Mantiply-like state (up 2, loaded bases, 0 outs recorded, 0 runs) -- P(outcome):')
print(round(sanity_pred[1, ], 3))
message('sanity: Diekman-like state (up 2 at entry, now 1 out, 3 runs already scored, bases empty) -- P(outcome):')
print(round(sanity_pred[2, ], 3))
