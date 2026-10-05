### League configuration
### Single source of truth for league-specific constants. Sourced by update_data.R and the Shiny app.

config <-
  list('league_id' = 1938674641,
       'league_name' = 'TMT Fantasy Football',
       'sport' = 'ffl',
       'season' = 2026,
       'n_teams' = 10,
       'n_playoff_teams' = 4,
       'reg_season_weeks' = 14,
       'playoff_weeks' = 15:16,
       'nsims' = 10000,
       ### Team scoring model for simulations
       'sim' = list('k_shrink' = 4,
                    ### Weight on ESPN projection vs. shrunk season average (as_of = completed weeks):
                    ### ramps linearly from start (after week 1) to end (after week `ramp_weeks`), then stays flat
                    'proj_weight_start' = 1,
                    'proj_weight_end' = 0.2,
                    'proj_ramp_weeks' = 10,
                    'prior_sd' = 22,
                    'prior_df' = 10))

### ESPN lineup slot ids (from the league's lineupSlotCounts)
lineup_slots <-
  c('0' = 'QB',
    '2' = 'RB',
    '4' = 'WR',
    '6' = 'TE',
    '16' = 'D/ST',
    '17' = 'K',
    '23' = 'FLEX',
    '20' = 'Bench',
    '21' = 'IR')

### Slots that count toward a team's score
starter_slots <- c(0, 2, 4, 6, 16, 17, 23)

espn_url <- function(season = config$season, league_id = config$league_id) {
  paste0('https://lm-api-reads.fantasy.espn.com/apis/v3/games/', config$sport,
         '/seasons/', season, '/segments/0/leagues/', league_id)
}
