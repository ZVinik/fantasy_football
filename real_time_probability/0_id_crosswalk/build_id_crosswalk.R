### Build ESPN <-> MLBAM player id crosswalk for win-probability pipeline (Stage 0)
###
### ESPN fantasy rosters key on an integer ESPN player id; MLB play-by-play keys
### on MLBAM id. This script builds a trusted map between them.
###
### Tier 1 (authoritative): Smart Fantasy Baseball Player ID Map (ESPNID -> MLBID).
### Tier 2 (fallback):      unique cleaned-name match against scraped MLB game logs.
### Anything still unresolved, or where the two sources disagree on the name, is
### flagged rather than silently joined. (A Tier 3 MLB StatsAPI name search can
### later mop up the handful of fringe players absent from both sources.)
###
### Inputs:  data/stats/**/daily_stats_*.csv, data/stats/**/mlb_*_logs.csv  (main repo)
### Outputs: real_time_probability/data/id_crosswalk.csv
###          real_time_probability/data/sfbb_playeridmap.csv (cached download)

library(tidyverse)
library(stringi)
library(here)
library(glue)

sfbb_url <- 'https://www.smartfantasybaseball.com/PLAYERIDMAPCSV'
out_dir <- here('real_time_probability/data')

clean_name <- function(x) {
  x %>%
    stri_trans_general('Latin-ASCII') %>%
    str_to_lower() %>%
    str_replace_all('\\.', '') %>%
    str_replace_all('\\b(jr|sr|ii|iii|iv|v)\\b', '') %>%
    str_replace_all('[^a-z ]', ' ') %>%
    str_squish()
}

### --- Source 1: SFBB id map -------------------------------------------------
sfbb_path <- file.path(out_dir, 'sfbb_playeridmap.csv')
download.file(sfbb_url, sfbb_path, mode = 'wb', quiet = TRUE)

sfbb <-
  read_csv(sfbb_path, col_types = cols(.default = 'c')) %>%
  filter(!is.na(ESPNID), ESPNID != '', !is.na(MLBID), MLBID != '') %>%
  transmute('espn_id' = as.integer(ESPNID),
            'mlbam_id' = as.integer(MLBID),
            'sfbb_name' = PLAYERNAME) %>%
  distinct(espn_id, .keep_all = TRUE)

### --- The ESPN ids we actually need to resolve ------------------------------
espn_players <-
  list.files(here('data/stats'), pattern = 'daily_stats_\\d{4}\\.csv',
             recursive = TRUE, full.names = TRUE) %>%
  map_dfr(~read_csv(.x, col_types = cols_only('player' = 'c',
                                              'player_id' = 'i',
                                              'scoring_period_id' = 'i'))) %>%
  group_by('espn_id' = player_id) %>%
  summarise('player' = last(player), .groups = 'drop')   # latest-seen name

### --- Source 2: unique cleaned-name -> mlbam from MLB game logs --------------
mlb_name_map <-
  list.files(here('data/stats'),
             pattern = 'mlb_(batting|pitching)_logs\\.csv',
             recursive = TRUE, full.names = TRUE) %>%
  map_dfr(~read_csv(.x, col_types = cols_only('player' = 'c', 'mlbam_id' = 'i'))) %>%
  distinct(player, mlbam_id) %>%
  mutate('key' = clean_name(player)) %>%
  group_by(key) %>%
  filter(n_distinct(mlbam_id) == 1) %>%   # drop true duplicate-name keys (resolve later)
  summarise('mlbam_id' = first(mlbam_id), .groups = 'drop')

### --- Tier 1 join -----------------------------------------------------------
crosswalk <-
  espn_players %>%
  left_join(sfbb, by = 'espn_id') %>%
  mutate('match_source' = if_else(!is.na(mlbam_id), 'sfbb', NA_character_))

### --- Tier 2 fallback for the rows SFBB missed ------------------------------
unmatched <-
  crosswalk %>%
  filter(is.na(mlbam_id)) %>%
  select(espn_id, player) %>%
  mutate('key' = clean_name(player)) %>%
  left_join(mlb_name_map, by = 'key')

crosswalk <-
  crosswalk %>%
  rows_update(unmatched %>%
                filter(!is.na(mlbam_id)) %>%
                transmute(espn_id, mlbam_id, 'match_source' = 'name_match'),
              by = 'espn_id',
              unmatched = 'ignore')

### --- Quality flags ---------------------------------------------------------
crosswalk <-
  crosswalk %>%
  mutate('name_agree' = is.na(sfbb_name) |
           clean_name(player) == clean_name(sfbb_name)) %>%
  mutate('resolved' = !is.na(mlbam_id))

write_csv(crosswalk %>% select(espn_id, mlbam_id, player, sfbb_name,
                               match_source, name_agree, resolved),
          file.path(out_dir, 'id_crosswalk.csv'))

### --- Summary ---------------------------------------------------------------
n_total <- nrow(crosswalk)
n_resolved <- sum(crosswalk$resolved)
message(glue('id_crosswalk.csv written: {n_resolved}/{n_total} resolved ',
             '({round(100 * n_resolved / n_total, 1)}%)'))
message(glue('  via SFBB:       {sum(crosswalk$match_source == "sfbb", na.rm = TRUE)}'))
message(glue('  via name match: {sum(crosswalk$match_source == "name_match", na.rm = TRUE)}'))

mismatch <- crosswalk %>% filter(resolved, !name_agree)
if (nrow(mismatch) > 0) {
  message(glue('  NAME DISAGREEMENTS to review ({nrow(mismatch)}):'))
  walk2(mismatch$player, mismatch$sfbb_name,
        ~message(glue('    espn "{.x}" <-> sfbb "{.y}"')))
}

unresolved <- crosswalk %>% filter(!resolved)
if (nrow(unresolved) > 0) {
  message(glue('  UNRESOLVED ({nrow(unresolved)}) - need Tier 3 / manual entry:'))
  walk2(unresolved$espn_id, unresolved$player,
        ~message(glue('    {.x}  {.y}')))
}
