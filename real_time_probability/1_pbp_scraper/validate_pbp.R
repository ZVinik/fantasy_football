### Validation harness for Stage 1: scrape a few dates, reconcile every game's
### parsed stat counts against the official box score, and report any mismatches.
### Run: Rscript real_time_probability/1_pbp_scraper/validate_pbp.R
source(here::here('real_time_probability/1_pbp_scraper/scrape_pbp.R'))

dates <- c('2026-06-20', '2026-06-21', '2026-06-22')
res <- scrape_pbp(season = 2026, dates = dates, write = FALSE)

cat('\n==== stat paths exercised ====\n')
print(res$events %>% count(stat) %>% arrange(desc(n)), n = 40)

cat('\n==== pitcher-game lines (role/CG capture) ====\n')
cat(nrow(res$pitchers), 'pitcher-game rows |',
    sum(res$pitchers$mlb_gs), 'MLB starts |', sum(res$pitchers$cg), 'CG\n')
print(res$pitchers %>%
        filter(mlb_gs == 1) %>%
        transmute(game_id, player, ip, er, k_pit, cg,
                  'qs' = outs >= 18 & er <= 3) %>%
        head(8))

cat('\n==== game_date vs naive UTC-truncated date ====\n')
gd_check <-
  res$moments %>%
  mutate('utc_date' = as.character(as.Date(end_time))) %>%
  filter(game_date != utc_date)
cat(n_distinct(gd_check$game_id), 'game(s) where a play`s UTC date differs from',
    'MLB`s officialDate (why game_date, not end_time truncation, must drive the',
    'roster/lineup join in Stage 2)\n')

cat('\n==== reconciliation ====\n')
if (nrow(res$recon) == 0) {
  cat('PERFECT across all games.\n')
} else {
  cat(nrow(res$recon), 'mismatched cells (tolerated if |diff| <= 1, see recon log):\n')
  print(res$recon, n = 100)
}
