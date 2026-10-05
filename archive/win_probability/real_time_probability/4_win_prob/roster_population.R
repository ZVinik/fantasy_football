### Shared Stage 4 helper: which (player, game-date) pairs count as "rostered
### in our league" for a given season, used to restrict the population any
### empirical distribution/table is built from (population membership only --
### scoring always comes from pbp, never from daily_stats' own point totals;
### see build_production_distributions.R's header for the full rationale on
### why the roster-selected population matters, especially for pitching).
###
### Mirrors build_timeline.R's own scoring-period -> calendar-date derivation
### (period 1 = the season's earliest scraped PBP date; see that script's
### header for why -- covers the international-series openers).
###
### Sourced by build_production_distributions.R and build_remaining_
### opportunity.R (the rest-of-start sampler needs the same "rostered
### starter" population Component 2 already defined -- extracted here rather
### than duplicated a second time).
###
### Requires `data_dir`, `seasons`, and `crosswalk` to already be defined in
### the sourcing script's environment.
build_roster_population <- function(season) {
  events <- read_csv(file.path(data_dir, glue('pbp_events_{season}.csv')), show_col_types = FALSE,
                      col_types = cols('game_date' = col_character(), .default = col_guess()))
  daily <- read_csv(here(glue('data/stats/{season}/daily_stats_{season}.csv')), show_col_types = FALSE)

  season_opening_day <- min(as.Date(events$game_date), na.rm = TRUE)
  sp_to_date <- tibble('scoring_period_id' = 1:max(daily$scoring_period_id)) %>%
    mutate('game_date' = as.character(season_opening_day + scoring_period_id - 1))

  daily_dated <-
    daily %>%
    filter(in_lineup) %>%
    inner_join(sp_to_date, by = 'scoring_period_id') %>%
    inner_join(crosswalk, by = c('player_id' = 'espn_id'))

  list(
    'batters' = daily_dated %>% filter(batter) %>% distinct(mlbam_id, game_date),
    'starts' = daily_dated %>% filter(pitcher, lineup_id == 14, start) %>% distinct(mlbam_id, game_date),
    ## `relief`: ANY pitcher lineup slot -- deliberately broad, used by
    ## Component 2 to gate which REAL relief appearances (mlb_gs==0 rows that
    ## already happened) count toward the base-points distribution. Fine
    ## there since it only ever inner-joins against appearances that occurred.
    'relief' = daily_dated %>% filter(pitcher) %>% distinct(mlbam_id, game_date),
    ## `relief_slot`: the TRUE RP roster slot (lineup_id==15) only. Needed
    ## wherever the denominator is "days with a real chance to appear in
    ## relief" (e.g. build_remaining_opportunity.R's RP appearance-RATE model)
    ## -- using the broad `relief` population there would silently mix in
    ## SP-slot days (lineup_id==14), which have an appearance rate near 0 by
    ## definition (a manager isn't expecting relief production from his SP
    ## slot) and drag the average down to something misleadingly sparse.
    ## Confirmed directly (2025): lineup_id==14 days have relief-appearance
    ## rate 0.0015 vs lineup_id==15 days at 0.347 -- pooling them (66%/34% mix)
    ## produced a league-wide rate of 0.118, when the true RP-slot rate is
    ## ~3x that.
    'relief_slot' = daily_dated %>% filter(pitcher, lineup_id == 15) %>% distinct(mlbam_id, game_date))
}
