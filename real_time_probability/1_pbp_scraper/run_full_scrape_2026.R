### One-off driver for the full 2026 regular-season scrape (opening day through
### the last completed date).
### Run: Rscript real_time_probability/1_pbp_scraper/run_full_scrape_2026.R
source(here::here('real_time_probability/1_pbp_scraper/scrape_pbp.R'))

dates <- as.character(seq(as.Date('2026-03-25'), as.Date('2026-06-29'), by = 'day'))
res <- scrape_pbp(season = 2026, dates = dates, write = TRUE)

cat('\n==== done ====\n')
cat('events:', nrow(res$events), '| moments:', nrow(res$moments),
    '| pitchers:', nrow(res$pitchers), '| recon cells:', nrow(res$recon),
    '| failed games:', length(res$failed), '\n')
