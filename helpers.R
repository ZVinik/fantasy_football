stripwhite <- function(x) gsub("\\s*$", "", gsub("^\\s*", "", x))

### ESPN position ids (player$defaultPositionId)
position_map <-
  c('1' = 'QB',
    '2' = 'RB',
    '3' = 'WR',
    '4' = 'TE',
    '5' = 'K',
    '16' = 'D/ST')

robust_scrape <- function(url, max_tries = 10) {
  for(i in 1:max_tries) {
    json <- suppressWarnings(try(jsonlite::fromJSON(url), silent = T))
    if(!inherits(json, 'try-error')) {
      return(json)
    }
    Sys.sleep(i)
  }
  stop('Failed to scrape: ', url)
}
