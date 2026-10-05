### Quick-and-dirty visualization of every head-to-head game within one
### matchup_id (a fantasy "week" is 6 simultaneous games, one per team pair),
### bundled into a single self-contained HTML file with one tab per game.
### Not a pipeline stage -- a sanity-check/shareable view of Stage 2's output.
### Run: Rscript real_time_probability/viz/viz_week_tabs.R <matchup_id>
### (defaults to the lowest covered matchup); writes
### data/timeline_matchup{id}_tabs.html
suppressMessages(library(tidyverse))
library(plotly)
library(glue)
library(here)
library(bslib)
library(htmltools)
library(base64enc)

data_dir <- here('real_time_probability/data')

args <- commandArgs(trailingOnly = TRUE)
tl_all <- read_csv(file.path(data_dir, 'timeline_2026.csv'), show_col_types = FALSE)
mid <- if (length(args) >= 1) as.integer(args[1]) else min(tl_all$matchup_id)

teams <- read_csv(here('data/stats/2026/teams_2026.csv'), show_col_types = FALSE)
schedule <- read_csv(here('data/stats/2026/schedule_2026.csv'), show_col_types = FALSE)
team_names <- setNames(teams$team, as.character(teams$team_id))

games <- schedule %>% filter(matchup_id == mid) %>% arrange(game_id)
tl <- tl_all %>% filter(matchup_id == mid)

## build one plotly step-chart for a single team-pair (one head-to-head game
## within the week), same design as viz_timeline.R: shared sequence index
## across both teams' moments (not wall-clock time) so overnight/between-game
## dead time doesn't dominate the x-axis.
build_game_plot <- function(team_a, team_b) {
  ## Several timeline rows can belong to the same real play (a 3-run HR is
  ## separate HR/RBI/RBI/RBI/R/R/R rows, one per scoring stat; a GIDP splits
  ## across two players -- the batter's -1 and the pitcher's +2 for the two
  ## outs). Group them back into a single plotted event per play, with one
  ## combined tooltip listing every player's stat lines, instead of a
  ## separate dot per stat/player. The grouping key is the play itself
  ## (end_time, description) WITHIN one team -- a play whose players are
  ## split across both fantasy teams (e.g. a GIDP: batter on one roster,
  ## pitcher on the other) still gets one dot per team, since each team's
  ## line is its own running total and can't share a point on the x/y plane;
  ## only same-team multi-player plays (e.g. a runner scoring on a
  ## teammate's hit) collapse into one dot. A recon correction has no real
  ## play to share a key with, so it's already its own group.
  g <- tl %>%
    filter(team_id %in% c(team_a, team_b)) %>%
    mutate('team' = team_names[as.character(team_id)],
           'pts_str' = sprintf('%+.1f', moment_points)) %>%
    group_by(team, team_id, end_time, description) %>%
    summarise('moment_points' = sum(moment_points),
              'stat_lines' = paste(glue('<b>{player}</b>: {category} ({pts_str})'), collapse = '<br>'),
              .groups = 'drop') %>%
    group_by(team, team_id) %>%
    arrange(end_time) %>%
    mutate('running_team_total' = cumsum(moment_points)) %>%
    ungroup() %>%
    mutate('total_str' = sprintf('%+.1f', moment_points),
           'time_str' = format(end_time, '%a %b %d %H:%M'),
           'hover' = glue('{time_str}<br>{stat_lines}<br>',
                          '{description}<br>total: {running_team_total}'))

  starts <- g %>%
    group_by(team, team_id) %>%
    slice_min(end_time, n = 1) %>%
    ungroup() %>%
    mutate('end_time' = min(g$end_time) - 1, 'running_team_total' = 0,
           'hover' = 'matchup start')

  plot_df <- bind_rows(starts, g) %>% arrange(team, end_time)

  seq_order <- plot_df %>% distinct(end_time) %>% arrange(end_time) %>%
    mutate('seq_idx' = row_number())
  plot_df <- plot_df %>% left_join(seq_order, by = 'end_time')

  day_ticks <- plot_df %>% mutate('day' = as.Date(end_time)) %>%
    group_by(day) %>% summarise('seq_idx' = min(seq_idx), .groups = 'drop')

  plot_ly(plot_df, x = ~seq_idx, y = ~running_team_total, color = ~team,
          colors = c('#2c7fb8', '#d95f0e'), type = 'scatter', mode = 'lines+markers',
          line = list(shape = 'hv', width = 2), marker = list(size = 4),
          text = ~hover, hoverinfo = 'text', height = 750) %>%
    layout(xaxis = list(title = '', tickvals = day_ticks$seq_idx,
                         ticktext = format(day_ticks$day, '%b %d')),
           yaxis = list(title = 'cumulative fantasy points'),
           hovermode = 'closest', legend = list(orientation = 'h', y = -0.15))
}

panels <- pmap(
  list(games$home_team_id, games$away_team_id, games$home_team, games$away_team),
  function(home_id, away_id, home_name, away_name) {
    nav_panel(title = glue('{home_name} vs {away_name}'),
              build_game_plot(home_id, away_id))
  })

page <- navset_tab(!!!panels)

## save_html() (unlike htmlwidgets::saveWidget) always writes a separate lib/
## dependency folder next to the HTML -- not shareable as a single file, and
## opening just the .html on its own shows a blank/broken page since the
## script/link tags 404 against the missing folder.
##
## Two approaches were tried and rejected before this one:
##  - a plain pandoc html->html round-trip: pandoc's HTML reader strips
##    arbitrary <script> blocks, leaving empty widget divs.
##  - htmlwidgets:::pandoc_self_contained_html (what saveWidget uses
##    internally): it's built for a specific minimal single-widget input
##    shape, not a full navset_tab document -- it wrapped our real HTML as
##    escaped TEXT inside a second document instead of embedding it, so the
##    browser just displayed raw markup.
##
## Instead, inline every lib/ dependency by hand: read each linked file's
## bytes directly and substitute them into the src=/href= attribute (raw
## text for js/css, a base64 data: URI for anything binary like fonts), so
## the final file has zero external references and is safe to open or share
## on its own.
tmp_dir <- file.path(tempdir(), glue('matchup{mid}_tabs'))
dir.create(tmp_dir, showWarnings = FALSE)
tmp_html <- file.path(tmp_dir, 'index.html')
save_html(page, tmp_html)

html_txt <- read_file(tmp_html)

mime_for <- function(path) {
  ext <- tolower(tools::file_ext(path))
  switch(ext, 'js' = 'application/javascript', 'css' = 'text/css',
         'woff' = 'font/woff', 'woff2' = 'font/woff2', 'ttf' = 'font/ttf',
         'png' = 'image/png', 'svg' = 'image/svg+xml', 'json' = 'application/json',
         'application/octet-stream')
}

## <script src="lib/foo.js"></script>  ->  <script>...</script>
js_matches <- str_match_all(html_txt, '<script src="(lib/[^"]+\\.js)"[^>]*></script>')[[1]]
for (i in seq_len(nrow(js_matches))) {
  full_tag <- js_matches[i, 1]
  rel_path <- js_matches[i, 2]
  full_path <- file.path(tmp_dir, rel_path)
  if (!file.exists(full_path)) next
  inline <- paste0('<script>', read_file(full_path), '</script>')
  html_txt <- str_replace(html_txt, fixed(full_tag), inline)
}

## <link href="lib/foo.css" ... />  ->  <style>...</style>
css_matches <- str_match_all(html_txt, '<link[^>]*href="(lib/[^"]+\\.css)"[^>]*/?>')[[1]]
for (i in seq_len(nrow(css_matches))) {
  full_tag <- css_matches[i, 1]
  rel_path <- css_matches[i, 2]
  full_path <- file.path(tmp_dir, rel_path)
  if (!file.exists(full_path)) next
  inline <- paste0('<style>', read_file(full_path), '</style>')
  html_txt <- str_replace(html_txt, fixed(full_tag), inline)
}

## any remaining lib/ reference (fonts, images, source maps, JSON) -> base64
## data URI, substituted directly in place of the path string (still inside
## whatever src=/href= attribute referenced it)
remaining <- str_match_all(html_txt, '(?:src|href)="(lib/[^"]+)"')[[1]]
for (rel_path in unique(remaining[, 2])) {
  full_path <- file.path(tmp_dir, rel_path)
  if (!file.exists(full_path)) next
  data_uri <- paste0('data:', mime_for(rel_path), ';base64,', base64encode(full_path))
  html_txt <- str_replace_all(html_txt, fixed(rel_path), data_uri)
}

out_path <- file.path(data_dir, glue('timeline_matchup{mid}_tabs.html'))
write_file(html_txt, out_path)
unlink(tmp_dir, recursive = TRUE)
message(glue('wrote {out_path}'))
