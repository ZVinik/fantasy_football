### Stage 3 training data: for every STARTER appearance, the (outs, er,
### pitch_count, base_state) state at every real moment during the outing,
### labeled with whether that appearance ultimately earned the Quality Start,
### CG-equivalent, and/or Shutout bonus. This is the row-level training set
### P(QS|state), P(CG-bonus|state) and P(SHO|state) are fit from -- one row
### per (game, pitcher, moment) a starter passed through while still pitching.
###
### base_state matters independently of (outs, er): 18 outs/3 ER with the
### bases loaded is a materially different QS risk than 18 outs/3 ER with the
### bases empty, since the very next play can retroactively push ER past 3
### with runners on but can't with the bases empty. Encoded as a compact
### string ("empty", "1" = runner on 1st only, "1_2" = 1st+2nd, "1_2_3" =
### loaded, etc.) from on_1b/on_2b/on_3b (already captured in pbp_moments,
### see Stage 1) rather than three separate columns, so it's one categorical
### grid dimension instead of three. Deliberately NOT an empty string for the
### bases-empty case: write_csv()/read_csv() round-trips a genuinely-empty
### string field as a blank CSV line, which vroom then silently drops as
### skippable rather than parsing it as a data row with an empty value --
### confirmed directly (a 3-row test frame with one "" value round-tripped to
### only 2 rows). A non-empty sentinel avoids the bug entirely.
###
### QS = outs>=18 & er<=3 (scoring_rules.csv). CG-bonus is the compound Layer-2
### outcome, not raw MLB cg: a normal complete game only keeps the +5 bonus if
### outs>21 (the CG-penalty rule strips it for a <=21-out/7-IP "complete"
### game, e.g. a rain-shortened or 7-inning doubleheader game), OR the Darvish
### rule grants the same +5 for >=27 outs without an official CG. See
### build_timeline.R's cg_bonus/darvish_bonus/cg_penalty logic, mirrored here.
###
### Run: Rscript real_time_probability/3_pitcher_ev/build_starter_state_stream.R
### Writes: real_time_probability/data/starter_state_stream_<seasons>.csv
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

  starters <- pitchers_raw %>% filter(mlb_gs == 1) %>%
    mutate('qs' = outs >= 18 & er <= 3,
           'cg_bonus' = (outs > 21 & cg == 1) | (outs >= 27 & cg == 0),
           ## the fantasy +5 shutout bonus fires two ways in build_timeline.R:
           ## the official MLB shutout stat (sho > 0), OR the Darvish-rule
           ## shutout add-on for a 9+ inning pitcher not credited an official
           ## CG who allowed 0 ER (outs >= 27 & cg == 0 & er == 0). Labelled
           ## here to match exactly which appearances earned that +5.
           'sho_bonus' = (sho > 0) | (outs >= 27 & cg == 0 & er == 0)) %>%
    select(game_id, 'pitcher_id' = mlbam_id, player, team, qs, cg_bonus, sho_bonus, 'final_outs' = outs)

  ## per-(moment, PITCHER) outs and er recorded, to accumulate a running state.
  ## Must key on mlbam_id, not just moment_id: a single play can attribute er
  ## to multiple different pitchers at once (e.g. two inherited runners from
  ## two different prior pitchers both score on the same play, each charged
  ## to their own responsiblePitcher per Stage 1) -- grouping by moment_id
  ## alone would sum ALL pitchers' er onto this moment and double up onto
  ## whichever single pitcher happens to be on the mound right then. Confirmed
  ## this actually happens: 277 moments in 2023 alone have `er` split across
  ## >1 pitcher (mostly inherited-runner scoring plays), same root cause as
  ## the run_allowed cross-attribution bug found and fixed in
  ## build_reliever_state_stream.R (Ryan Yarbrough, 2023-04-01, game 718751).
  outs_by_moment <-
    events %>% filter(stat == 'outs') %>%
    group_by(game_id, moment_id, mlbam_id) %>% summarise('outs_this' = sum(n), .groups = 'drop')
  er_by_moment <-
    events %>% filter(stat == 'er') %>%
    group_by(game_id, moment_id, mlbam_id) %>% summarise('er_this' = sum(n), .groups = 'drop')

  ## only moments belonging to a starter's OWN appearance count toward his state
  ## stream -- once a reliever takes over, the starter's stream has ended (his
  ## final row IS his final state, already captured by pitchers_raw).
  stream <-
    moments %>%
    filter(kind %in% c('at_bat', 'action'), !is.na(pitcher_id)) %>%
    inner_join(starters, by = c('game_id', 'pitcher_id')) %>%
    left_join(outs_by_moment, by = c('game_id', 'moment_id', 'pitcher_id' = 'mlbam_id')) %>%
    left_join(er_by_moment, by = c('game_id', 'moment_id', 'pitcher_id' = 'mlbam_id')) %>%
    mutate('outs_this' = replace_na(outs_this, 0), 'er_this' = replace_na(er_this, 0)) %>%
    arrange(game_id, pitcher_id, moment_id) %>%
    group_by(game_id, pitcher_id) %>%
    mutate('outs_so_far' = cumsum(outs_this), 'er_so_far' = cumsum(er_this)) %>%
    ungroup() %>%
    mutate('base_state_raw' = paste(if_else(!is.na(on_1b), '1', ''),
                                     if_else(!is.na(on_2b), '2', ''),
                                     if_else(!is.na(on_3b), '3', ''), sep = '_') %>%
             str_remove_all('^_+|_+$') %>% str_replace_all('_+', '_'),
           'base_state' = if_else(base_state_raw == '', 'empty', base_state_raw)) %>%
    transmute(game_id, pitcher_id, player, team, moment_id, end_time,
              'outs' = outs_so_far, 'er' = er_so_far, pitch_count, base_state,
              qs, cg_bonus, sho_bonus, 'season' = season)

  stream
}

stream_all <- map_dfr(seasons, build_one_season)
write_csv(stream_all, file.path(data_dir, glue('starter_state_stream_{min(seasons)}_{max(seasons)}.csv')))

message(glue('{nrow(stream_all)} (game x pitcher x moment) state rows across ',
             '{n_distinct(stream_all$game_id, stream_all$pitcher_id)} starter appearances, ',
             'seasons {paste(seasons, collapse = \", \")}'))
app <- distinct(stream_all, game_id, pitcher_id, qs, cg_bonus, sho_bonus)
message(glue('QS rate: {round(mean(app$qs), 4)} ({sum(app$qs)}) | ',
             'CG-bonus rate: {round(mean(app$cg_bonus), 4)} ({sum(app$cg_bonus)}) | ',
             'SHO rate: {round(mean(app$sho_bonus), 4)} ({sum(app$sho_bonus)})'))
