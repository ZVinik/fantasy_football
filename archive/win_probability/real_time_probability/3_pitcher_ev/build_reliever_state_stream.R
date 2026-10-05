### Stage 3 training data: for every RELIEVER appearance, the state at every
### real moment from entry onward -- entry context (fixed for the appearance:
### score margin, inning/half, outs, baserunners at the moment he entered,
### from pitcher_entry_context_<season>.csv) PLUS how the appearance has
### evolved SINCE entry (outs recorded, runs allowed, current baserunners) --
### labeled with the appearance's eventual save/hold/blown_save/none outcome.
### This is the row-level training set the reliever outcome model is fit
### from -- one row per (game, pitcher, moment) a reliever passed through
### while still pitching, following on from his entry.
###
### Outcome is a 5-class MUTUALLY EXCLUSIVE label: save, hold, blown_save,
### no_decision, or none. save/hold/blown_save are the three MLB-credited
### outcomes (confirmed mutually exclusive directly from pbp_pitchers). The
### remaining two split what would otherwise be one big "not save/hold/
### blown_save" bucket, based on the official save-SITUATION gate (Rule
### 9.19(d), see below): entries that meet the situation gate but still
### resolve to none of the three official stats are "no_decision" (a real,
### fairly common outcome -- ~7% of situation-eligible entries). Confirmed
### with a real example, and the exact mechanism behind it: Joe Mantiply
### (2023-08-14, ARI@COL) entered up 2 in the bottom 8th and allowed 3
### straight singles -- bases loaded, 0 outs -- before being pulled for
### Scott McGough, who then allowed those 3 inherited runners to score.
### Mantiply is charged the 3 runs/ER and the LOSS via responsiblePitcher
### (same rule as the Diekman case above), but gets NO blown save, because
### -- exactly like the save/blown_save rule itself -- a blown save requires
### the run to score while THAT pitcher is the active pitcher on the mound;
### the runs scored on McGough's watch, not Mantiply's. This is directly
### visible in this very stream: Mantiply's own runs_since_entry stays at 0
### across all 3 of his moments (confirmed), even as his base_state
### deteriorates from "1" -> "1_2" -> "1_2_3" and he's pulled with 0 outs
### recorded -- a real, learnable state-driven pattern (loaded bases +
### 0 outs + 0 runs *yet*), not noise, so no_decision is kept as its own
### class rather than dropped or folded into "none". Entries that never meet
### the situation gate at all are "none" -- this is close to deterministic
### from entry context alone (trailing/tied at entry -> always none) and is
### NOT part of the fitted model; see fit_reliever_outcome_model.R.
###
### Entry context alone separates the situation-gated outcomes very strongly
### (e.g. 9th inning + 1-3 run lead -> ~82% save/15% blown_save), but is
### fixed at entry and can't react to what happens next -- a reliever who's
### allowed 2 runs since entering a save situation is heading toward a blown
### save right now in a way his entry context alone doesn't capture. Hence
### this live-updating stream, mirroring build_starter_state_stream.R's
### design for starters but conditioned on entry context instead of blank.
###
### CRITICAL: runs since entry are tracked via the moment's ACTIVE pitcher
### (pbp_moments.pitcher_id at the moment a run scores), NOT via
### run_allowed's responsiblePitcher attribution. These are two genuinely
### different, both-correct MLB concepts that happen to look similar:
### - er/run_allowed (box score pitching line) use responsiblePitcher -- the
###   pitcher who put a runner ON BASE is charged if that runner scores,
###   even after a pitching change, so a reliever isn't unfairly charged an
###   "earned" run for someone else's baserunner.
### - save/hold/blown_save are about who is ACTUALLY PITCHING when a run
###   scores, full stop, regardless of who put the runner on base.
### These can charge DIFFERENT pitchers for the same run. Caught via a real,
### user-verified example: Jake Diekman entered game 718764 (2023-03-31,
### CWS @ HOU, bottom 7th) with the bases loaded (inherited from Kendall
### Graveman) and immediately allowed a 3-run double on his first batter
### faced. The box score charges those 3 runs/ER to GRAVEMAN (responsible
### pitcher for the baserunners) -- Diekman's own line shows only 1 run/ER,
### from a separate play. But Diekman is charged the BLOWN SAVE, because
### those 3 runs scored while HE was pitching. Using run_allowed here would
### have shown Diekman's runs_since_entry staying at 0 through the play that
### actually blew the save -- exactly backwards for this model's purpose.
### Fixed by joining `run` events (attributed to the scoring RUNNER, not a
### pitcher) to pbp_moments.pitcher_id at that same moment_id.
###
### Run: Rscript real_time_probability/3_pitcher_ev/build_reliever_state_stream.R
### Writes: real_time_probability/data/reliever_state_stream_<seasons>.csv
suppressMessages(library(tidyverse))
library(here)
library(glue)

data_dir <- here('real_time_probability/data')
seasons <- c(2023, 2024, 2025)

build_one_season <- function(season) {
  moments <- read_csv(file.path(data_dir, glue('pbp_moments_{season}.csv')), show_col_types = FALSE,
                       col_types = cols('game_date' = col_character(), .default = col_guess()))
  events <- read_csv(file.path(data_dir, glue('pbp_events_{season}.csv')), show_col_types = FALSE,
                      col_types = cols('game_date' = col_character(), .default = col_guess()))
  pitchers_raw <- read_csv(file.path(data_dir, glue('pbp_pitchers_{season}.csv')), show_col_types = FALSE,
                            col_types = cols('game_date' = col_character(), .default = col_guess()))
  entry_context <- read_csv(file.path(data_dir, glue('pitcher_entry_context_{season}.csv')), show_col_types = FALSE)

  ## save-situation gate (MLB Rule 9.19(d), the entry-condition clauses only --
  ## the duration-based clause "(3) pitches >= 3 innings" can't be evaluated
  ## from entry state alone and is deliberately omitted, see fit script):
  ##   (1) enters with a lead of 1-3 runs, OR
  ##   (2) enters with the potential tying run on base, at bat, or on deck --
  ##       i.e. one of the next 2 batters, combined with existing baserunners,
  ##       could plausibly represent the tying run: margin <= runners_on + 2.
  ## Validated against 3 seasons of real outcomes: covers 99.1% of actual
  ## save/hold/blown_save appearances (the 0.9% miss is explained by the
  ## omitted duration clause -- large leads with extended relief outings).
  situation_gate <- entry_context %>%
    mutate('runners_on' = rowSums(cbind(!is.na(entry_on_1b), !is.na(entry_on_2b), !is.na(entry_on_3b))),
           'save_situation' = (entry_margin >= 1 & entry_margin <= 3) |
             (entry_margin >= 1 & entry_margin <= runners_on + 2)) %>%
    select(game_id, 'pitcher_id' = mlbam_id, save_situation)

  ## outcome label: save/hold/blown_save are mutually exclusive (verified
  ## directly against the box score). Everything else splits on the situation
  ## gate: a save-situation entry that resolves to none of the three official
  ## stats is "no_decision" (a real, state-driven outcome -- see header,
  ## e.g. Joe Mantiply loading the bases with 0 outs before being pulled,
  ## with no run yet scored on HIS watch when he left). An entry that was
  ## never in a save situation at all is "none".
  relievers <- pitchers_raw %>%
    filter(mlb_gs == 0) %>%
    left_join(situation_gate, by = c('game_id', 'mlbam_id' = 'pitcher_id')) %>%
    mutate('outcome' = case_when(save > 0 ~ 'save', hold > 0 ~ 'hold',
                                  blown_save > 0 ~ 'blown_save',
                                  save_situation ~ 'no_decision', TRUE ~ 'none')) %>%
    select(game_id, 'pitcher_id' = mlbam_id, outcome)

  ## per-(moment, PITCHER) outs recorded, to accumulate outs since entry.
  ## Must key on mlbam_id, not just moment_id: when a pitching change happens
  ## on the same play as a scoring event (e.g. a reliever enters on a play
  ## where the batter hits a sac fly that scores an inherited runner), a
  ## single moment can carry stats for two different pitchers at once.
  ## Grouping by moment_id alone (as build_starter_state_stream.R does) is
  ## safe there because a starter's own outing never has a mid-play
  ## substitution to split against; a reliever's entry moment specifically can.
  ## Caught via a real example: Ryan Yarbrough (2023-04-01, game 718751)
  ## entered mid-play on a sac fly that scored an inherited runner charged to
  ## the PREVIOUS pitcher -- grouping by moment_id alone attributed that run
  ## to Yarbrough too.
  outs_by_moment <-
    events %>% filter(stat == 'outs') %>%
    group_by(game_id, moment_id, mlbam_id) %>% summarise('outs_this' = sum(n), .groups = 'drop')

  ## runs scored while EACH pitcher was actually on the mound (see header) --
  ## `run` events are attributed to the scoring RUNNER, not a pitcher, so
  ## cross-reference each run's moment_id against pbp_moments' pitcher_id at
  ## that same moment to find who was pitching when it happened.
  runs_by_moment <-
    events %>% filter(stat == 'run') %>%
    left_join(moments %>% select(game_id, moment_id, 'active_pitcher_id' = pitcher_id),
              by = c('game_id', 'moment_id')) %>%
    filter(!is.na(active_pitcher_id)) %>%
    group_by(game_id, moment_id, 'mlbam_id' = active_pitcher_id) %>%
    summarise('runs_this' = sum(n), .groups = 'drop')

  ## a reliever's OWN moments from entry onward: his entry_end_time marks the
  ## first moment he inherited (see build_entry_context.R); every moment at or
  ## after that where he's the active pitcher belongs to this appearance.
  entry_slim <- entry_context %>%
    select(game_id, 'pitcher_id' = mlbam_id, entry_end_time, entry_inning, entry_half, entry_outs,
           entry_on_1b, entry_on_2b, entry_on_3b, entry_margin, is_home_pitcher) %>%
    mutate('entry_base_state_raw' = paste(if_else(!is.na(entry_on_1b), '1', ''),
                                           if_else(!is.na(entry_on_2b), '2', ''),
                                           if_else(!is.na(entry_on_3b), '3', ''), sep = '_') %>%
             str_remove_all('^_+|_+$') %>% str_replace_all('_+', '_'),
           'entry_base_state' = if_else(entry_base_state_raw == '', 'empty', entry_base_state_raw)) %>%
    select(-entry_on_1b, -entry_on_2b, -entry_on_3b, -entry_base_state_raw)

  stream <-
    moments %>%
    filter(kind %in% c('at_bat', 'action'), !is.na(pitcher_id)) %>%
    inner_join(entry_slim, by = c('game_id', 'pitcher_id')) %>%
    filter(end_time >= entry_end_time) %>%
    inner_join(relievers, by = c('game_id', 'pitcher_id')) %>%
    left_join(outs_by_moment, by = c('game_id', 'moment_id', 'pitcher_id' = 'mlbam_id')) %>%
    left_join(runs_by_moment, by = c('game_id', 'moment_id', 'pitcher_id' = 'mlbam_id')) %>%
    mutate('outs_this' = replace_na(outs_this, 0), 'runs_this' = replace_na(runs_this, 0)) %>%
    arrange(game_id, pitcher_id, moment_id) %>%
    group_by(game_id, pitcher_id) %>%
    mutate('outs_since_entry' = cumsum(outs_this), 'runs_since_entry' = cumsum(runs_this)) %>%
    ungroup() %>%
    mutate('base_state_raw' = paste(if_else(!is.na(on_1b), '1', ''),
                                     if_else(!is.na(on_2b), '2', ''),
                                     if_else(!is.na(on_3b), '3', ''), sep = '_') %>%
             str_remove_all('^_+|_+$') %>% str_replace_all('_+', '_'),
           'base_state' = if_else(base_state_raw == '', 'empty', base_state_raw)) %>%
    transmute(game_id, pitcher_id, moment_id, end_time,
              entry_inning, entry_half, entry_outs, entry_base_state, entry_margin,
              'outs_since_entry' = outs_since_entry, 'runs_since_entry' = runs_since_entry,
              base_state, outcome, 'season' = season)

  stream
}

stream_all <- map_dfr(seasons, build_one_season)
write_csv(stream_all, file.path(data_dir, glue('reliever_state_stream_{min(seasons)}_{max(seasons)}.csv')))

app <- distinct(stream_all, game_id, pitcher_id, outcome)
message(glue('{nrow(stream_all)} (game x pitcher x moment) state rows across ',
             '{nrow(app)} reliever appearances, seasons {paste(seasons, collapse = \", \")}'))
outcome_rate <- function(lab) glue('{lab} {round(mean(app$outcome == lab), 4)} ({sum(app$outcome == lab)})')
message(glue('outcome rates: {outcome_rate("save")} | {outcome_rate("hold")} | ',
             '{outcome_rate("blown_save")} | {outcome_rate("no_decision")} | {outcome_rate("none")}'))
