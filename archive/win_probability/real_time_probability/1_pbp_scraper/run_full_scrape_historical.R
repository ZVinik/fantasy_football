### Driver for the historical MLB-wide play-by-play scrape (2023-2025), used
### to train Stage 3's in-progress pitcher EV model. Unlike the fantasy-league
### stages, Stage 3 is a property of MLB pitching in general -- not this
### league's rosters or scoring rules -- so this pulls every regular-season
### MLB game each year, not scoped to any fantasy roster (scrape_pbp_game()
### already scrapes every game on a date regardless of who's rostered where;
### the 2026-only history so far was purely a function of the date range
### passed in, not a scraper limitation -- see run_full_scrape_2026.R).
###
### Date ranges are each year's actual MLB regularSeasonStartDate/
### regularSeasonEndDate (statsapi.mlb.com/api/v1/seasons), not guessed --
### 2024 starts unusually early (2024-03-20, the Seoul Series opener).
###
### Run: Rscript real_time_probability/1_pbp_scraper/run_full_scrape_historical.R
source(here::here('real_time_probability/1_pbp_scraper/scrape_pbp.R'))

season_ranges <- list(
  '2023' = c('2023-03-30', '2023-10-01'),
  '2024' = c('2024-03-20', '2024-09-29'),
  '2025' = c('2025-03-18', '2025-09-28'))

for (yr in names(season_ranges)) {
  rng <- season_ranges[[yr]]
  dates <- as.character(seq(as.Date(rng[1]), as.Date(rng[2]), by = 'day'))
  message(glue('\n==== scraping season {yr} ({rng[1]}..{rng[2]}, {length(dates)} dates) ===='))
  res <- scrape_pbp(season = as.integer(yr), dates = dates, write = TRUE)
  cat(glue('season {yr} done -- events: {nrow(res$events)} | moments: {nrow(res$moments)} | ',
           'pitchers: {nrow(res$pitchers)} | recon cells: {nrow(res$recon)} | ',
           'failed games: {length(res$failed)}\n\n'))
}
