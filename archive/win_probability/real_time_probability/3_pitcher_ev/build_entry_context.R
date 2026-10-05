### Stage 3 input: the game state a RELIEVER inherits at the moment he enters
### an appearance -- score margin, inning/half, outs, and baserunners, all
### evaluated at the moment BEFORE his first pitch, not his own first-play
### result (which already reflects what he did with that inherited state).
###
### Mechanics: pbp_moments' on_1b/on_2b/on_3b, home_score/away_score are
### "state as of the END of this moment" snapshots (see Stage 1). So a new
### pitcher's own first moment shows the OUTCOME of his first batter faced,
### not what he walked into. The state he inherited is the PRIOR moment's
### state -- true whether that's a clean half-inning-turnover entry (prior
### moment = last out of the other half, bases reset to empty) or a genuine
### mid-inning substitution (prior moment = whatever the previous pitcher
### left on the bases). One mechanism (lag by moment order within game)
### covers both cases with no special-casing.
###
### Only true relief entries get a row -- a starting pitcher's "entry" (game's
### first pitch, always 0-0/0 outs/bases empty) carries no uncertainty and
### isn't a modeling question.
###
### Run: Rscript real_time_probability/3_pitcher_ev/build_entry_context.R
### Writes: real_time_probability/data/pitcher_entry_context_<season>.csv,
### one per season in `seasons` below.
suppressMessages(library(tidyverse))
library(here)
library(glue)

data_dir <- here('real_time_probability/data')
seasons <- c(2023, 2024, 2025, 2026)

build_entry_context <- function(season) {
  moments <- read_csv(file.path(data_dir, glue('pbp_moments_{season}.csv')), show_col_types = FALSE,
                       col_types = cols('game_date' = col_character(), .default = col_guess()))
  events <- read_csv(file.path(data_dir, glue('pbp_events_{season}.csv')), show_col_types = FALSE,
                      col_types = cols('game_date' = col_character(), .default = col_guess()))
  pitchers_raw <- read_csv(file.path(data_dir, glue('pbp_pitchers_{season}.csv')), show_col_types = FALSE,
                            col_types = cols('game_date' = col_character(), .default = col_guess()))

  ## per-moment outs recorded, for within-half-inning outs-before tracking. Only
  ## at_bat/action moments carry real game state; a box_score_patch (recon)
  ## moment has NA state throughout and must not be treated as a real play in
  ## the sequence.
  outs_by_moment <-
    events %>%
    filter(stat == 'outs') %>%
    group_by(game_id, moment_id) %>%
    summarise('outs_this' = sum(n), .groups = 'drop')

  game_moments <-
    moments %>%
    filter(kind %in% c('at_bat', 'action')) %>%
    left_join(outs_by_moment, by = c('game_id', 'moment_id')) %>%
    mutate('outs_this' = replace_na(outs_this, 0)) %>%
    arrange(game_id, moment_id) %>%
    group_by(game_id, inning, half) %>%
    mutate('half_inning_outs_before' = lag(cumsum(outs_this), default = 0)) %>%
    ungroup() %>%
    group_by(game_id) %>%
    arrange(moment_id, .by_group = TRUE) %>%
    mutate('prev_pitcher_id' = lag(pitcher_id), 'prev_on_1b' = lag(on_1b),
           'prev_on_2b' = lag(on_2b), 'prev_on_3b' = lag(on_3b),
           'prev_home_score' = lag(home_score), 'prev_away_score' = lag(away_score)) %>%
    ungroup()

  ## a pitcher's very first moment in the game (no prior row, or the game's
  ## starter) is excluded below via the mlb_gs join -- only appearances where
  ## MLB's own box score marks gamesStarted == 0 get an entry-context row.
  change_points <-
    game_moments %>%
    filter(!is.na(prev_pitcher_id), pitcher_id != prev_pitcher_id) %>%
    group_by(game_id, pitcher_id) %>%
    slice_min(moment_id, n = 1) %>%
    ungroup()

  relievers <-
    pitchers_raw %>%
    filter(mlb_gs == 0) %>%
    select(game_id, 'pitcher_id' = mlbam_id, player, team, game_date)

  entry_context <-
    change_points %>%
    select(-game_date) %>%
    inner_join(relievers, by = c('game_id', 'pitcher_id')) %>%
    transmute(game_id, game_date, mlbam_id = pitcher_id, player, team,
              'entry_end_time' = end_time, 'entry_inning' = inning, 'entry_half' = half,
              'entry_outs' = half_inning_outs_before,
              'entry_on_1b' = prev_on_1b, 'entry_on_2b' = prev_on_2b, 'entry_on_3b' = prev_on_3b,
              'entry_home_score' = prev_home_score, 'entry_away_score' = prev_away_score,
              ## margin from the ENTERING pitcher's own team perspective: his team's
              ## score minus the opponent's, positive = leading. team_id/side isn't
              ## carried on pbp_moments, so infer via whether he's the home or away
              ## pitcher from pbp_pitchers' team abbreviation vs the box score side --
              ## simpler: a pitcher only ever pitches when his team is on defense, and
              ## the defense's half is 'top' for the home team, 'bottom' for the away
              ## team (home team bats in the bottom half).
              'is_home_pitcher' = entry_half == 'top',
              'entry_margin' = if_else(is_home_pitcher, entry_home_score - entry_away_score,
                                        entry_away_score - entry_home_score)) %>%
    mutate('season' = season)

  write_csv(entry_context, file.path(data_dir, glue('pitcher_entry_context_{season}.csv')))

  n_relievers <- n_distinct(relievers$game_id, relievers$pitcher_id)
  message(glue('season {season}: {nrow(entry_context)} / {n_relievers} reliever appearances ',
               'captured with entry context ({n_relievers - nrow(entry_context)} missing)'))

  ## a reliever appearance can be missing an entry-context row if his very
  ## first moment in pbp_moments has no PRIOR moment at all in the game (e.g.
  ## the entire top of an inning is missing from the feed) -- rare, but should
  ## be visible rather than silently dropped
  missing <-
    relievers %>%
    anti_join(entry_context, by = c('game_id', 'pitcher_id' = 'mlbam_id'))
  if (nrow(missing) > 0) {
    message(glue('  {nrow(missing)} reliever appearances with no derivable entry context:'))
    print(missing, n = 20)
  }

  invisible(entry_context)
}

walk(seasons, build_entry_context)
