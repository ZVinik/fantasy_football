### Quick-and-dirty visualization of Stage 2's season timeline: one matchup's
### two teams, running point total over the week, with hover detail per
### moment -- PLUS Stage 4's win probability in a second panel underneath,
### sharing the same de-dead-timed x-axis. Not a deliverable -- just a
### sanity-check view while Stages 2-4 are built out.
### Run: Rscript real_time_probability/viz/viz_timeline.R <matchup_id> [fantasy_game_id] [season]
### (defaults to the first covered matchup / its first pairing / 2026 if
### arguments are omitted)
### Opens real_time_probability/data/timeline_matchup{id}_viz.html
suppressMessages(library(tidyverse))
library(plotly)
library(glue)
library(here)

data_dir <- here('real_time_probability/data')

args <- commandArgs(trailingOnly = TRUE)
season_for_viz <- if (length(args) >= 3) as.integer(args[3]) else 2026
tl_all <- read_csv(file.path(data_dir, glue('timeline_{season_for_viz}.csv')), show_col_types = FALSE,
                    col_types = cols('game_date' = col_character(), .default = col_guess()))
mid <- if (length(args) >= 1) as.integer(args[1]) else min(tl_all$matchup_id)

teams <- read_csv(here(glue('data/stats/{season_for_viz}/teams_{season_for_viz}.csv')), show_col_types = FALSE)
schedule <- read_csv(here(glue('data/stats/{season_for_viz}/schedule_{season_for_viz}.csv')), show_col_types = FALSE)
matchup_row <- schedule %>% filter(matchup_id == mid)
fantasy_game_id <- if (length(args) >= 2) as.integer(args[2]) else matchup_row$game_id[1]
pairing_row <- matchup_row %>% filter(game_id == fantasy_game_id)

team_names <- setNames(teams$team, as.character(teams$team_id))

## --- Stage 4 win probability for this exact pairing --------------------------
message('Building win probability for this pairing (Stage 4 engine)...')
wp_src <- readLines(here('real_time_probability/4_win_prob/win_prob.R'))
commandArgs <- function(trailingOnly = TRUE) as.character(season_for_viz)
cut_idx <- grep('^pairings <-', wp_src)
eval(parse(text = wp_src[1:(cut_idx - 1)]), envir = globalenv())
wp_df <- build_matchup_wp(mid, fantasy_game_id)

pairing_team_ids <- c(pairing_row$home_team_id[1], pairing_row$away_team_id[1])
tl <- tl_all %>% filter(matchup_id == mid, team_id %in% pairing_team_ids)
matchup_dates <- range(as.Date(tl$game_date))

tl <- tl %>%
  mutate('team' = team_names[as.character(team_id)],
         'pts_str' = sprintf('%+.1f', moment_points),
         'time_str' = format(end_time, '%a %b %d %H:%M'),
         'hover' = glue('{time_str}<br>{player}: {category} ({pts_str})<br>{description}<br>',
                        'total: {running_team_total}'))

## a zero-point starting row per team so both lines begin at the same origin
starts <-
  tl %>%
  group_by(team, team_id) %>%
  slice_min(end_time, n = 1) %>%
  ungroup() %>%
  mutate('end_time' = min(tl$end_time) - 1, 'running_team_total' = 0,
         'hover' = 'matchup start')

plot_df <- bind_rows(starts, tl) %>% arrange(team, end_time)

## Plotting against wall-clock time leaves huge flat gaps overnight and between
## games, squeezing all the real action into thin slivers. Instead, rank every
## moment (across both teams combined) into a single shared sequence index --
## every step gets equal horizontal space regardless of how much real time
## passed, and the dead time disappears. Day boundaries are kept as x-axis
## tick labels so you can still tell where each day starts.
## seq_order's timestamp set is the UNION of the score timeline's moments
## AND wp_df's own moments (real scoring plays + synthetic roster_change/
## matchup_end rows at 8am ET) -- an earlier version built it from plot_df
## alone, so a synthetic wp_df row whose exact timestamp didn't already
## exist in the score timeline (every roster_change marker) had no seq_idx
## to join to and was silently dropped from the WP panel entirely.
seq_order <-
  bind_rows(plot_df %>% distinct(end_time), wp_df %>% distinct(end_time)) %>%
  distinct(end_time) %>%
  arrange(end_time) %>%
  mutate('seq_idx' = row_number())

plot_df <- plot_df %>% left_join(seq_order, by = 'end_time')

day_ticks <-
  plot_df %>%
  mutate('day' = as.Date(end_time)) %>%
  group_by(day) %>%
  summarise('seq_idx' = min(seq_idx), .groups = 'drop')

p_score <-
  plot_ly(plot_df, x = ~seq_idx, y = ~running_team_total, color = ~team,
          colors = c('#2c7fb8', '#d95f0e'), type = 'scatter', mode = 'lines+markers',
          line = list(shape = 'hv', width = 2), marker = list(size = 4),
          text = ~hover, hoverinfo = 'text', legendgroup = ~team) %>%
  layout(yaxis = list(title = 'cumulative fantasy points'))

## --- win probability panel, on the SAME de-dead-timed seq_idx axis -----------
## wp_df is one row per SCORING EVENT (both teams pooled), PLUS synthetic
## `roster_change` rows (one per team per day its roster changed, 8am ET)
## and a `matchup_end` row once the matchup has fully finished (see
## win_prob.R). Match each wp row to plot_df's seq_idx by end_time.
##
## Hover text mirrors the score panel's level of detail instead of just
## "time + probability" -- a user asked for the WP chart to be tied to the
## actual plays the same way the score chart already is. For a real
## scoring play: which team's play, the player, and the play description
## (`description` -- carried through win_prob.R's output alongside `event`
## for exactly this purpose). For a roster_change row: which team and the
## specific Added/Dropped player names (also `description`, built in
## win_prob.R from that day's actual roster diff). For matchup_end: just
## the label.
team_a_name <- team_names[[as.character(wp_df$team_a[1])]]
team_b_name <- team_names[[as.character(wp_df$team_b[1])]]
wp_plot_df <- wp_df %>%
  inner_join(seq_order, by = 'end_time') %>%
  mutate('wp_pct' = wp_after * 100,
         'time_str' = format(end_time, '%a %b %d %H:%M'),
         'event_team_name' = if_else(is.na(team_id), NA_character_, team_names[as.character(team_id)]),
         ## wp_delta is in probability units (e.g. 0.023), NOT percentage
         ## points -- scale by 100 to match wp_pct's units before formatting.
         ## The very first row has no prior WP to diff against (wp_delta is
         ## NA there), shown as "(matchup start)" rather than a blank/NA line.
         'delta_pct' = wp_delta * 100,
         'delta_str' = case_when(
           is.na(delta_pct) ~ '(matchup start)',
           delta_pct >= 0 ~ glue('+{sprintf("%.1f", delta_pct)} pts for {team_a_name}'),
           TRUE ~ glue('{sprintf("%.1f", delta_pct)} pts for {team_a_name} (+{sprintf("%.1f", -delta_pct)} for {team_b_name})')),
         'wp_hover' = case_when(
           event == 'roster_change' ~ glue('{time_str}<br><b>Roster change — {event_team_name}</b><br>{description}<br>',
                                            'P({team_a_name} wins) = {round(wp_pct, 1)}%<br>Δ WP: {delta_str}'),
           event == 'matchup_end' ~ glue('{time_str}<br><b>{description}</b><br>',
                                          'P({team_a_name} wins) = {round(wp_pct, 1)}%<br>Δ WP: {delta_str}'),
           TRUE ~ glue('{time_str}<br>{event_team_name}: {event}<br>{description}<br>',
                       'P({team_a_name} wins) = {round(wp_pct, 1)}%<br>Δ WP: {delta_str}')))

roster_change_pts <- wp_plot_df %>% filter(event == 'roster_change')

p_wp <-
  plot_ly() %>%
  add_trace(data = wp_plot_df, x = ~seq_idx, y = ~wp_pct, type = 'scatter', mode = 'lines',
            line = list(shape = 'hv', width = 2, color = '#2c7fb8'),
            text = ~wp_hover, hoverinfo = 'text', showlegend = FALSE) %>%
  add_trace(data = roster_change_pts, x = ~seq_idx, y = ~wp_pct, type = 'scatter', mode = 'markers',
            marker = list(size = 9, symbol = 'diamond', color = '#6a3d9a',
                          line = list(color = 'white', width = 1)),
            text = ~wp_hover, hoverinfo = 'text', showlegend = FALSE) %>%
  layout(yaxis = list(title = glue('P({team_a_name} wins), %'), range = c(0, 100)),
         shapes = list(list(type = 'line', x0 = 0, x1 = 1, xref = 'paper',
                             y0 = 50, y1 = 50, line = list(dash = 'dash', color = 'gray'))))

p <-
  subplot(p_score, p_wp, nrows = 2, shareX = TRUE, titleY = TRUE, heights = c(0.6, 0.4)) %>%
  layout(title = glue('Matchup {mid}: {format(matchup_dates[1], "%b %d")} .. ',
                       '{format(matchup_dates[2], "%b %d")} -- running point total + win probability'),
         xaxis2 = list(title = '', tickvals = day_ticks$seq_idx, ticktext = format(day_ticks$day, '%b %d')),
         hovermode = 'closest', legend = list(orientation = 'h', y = -0.1))

out_path <- file.path(data_dir, glue('timeline_matchup{mid}_viz.html'))
htmlwidgets::saveWidget(p, out_path, selfcontained = TRUE)
message(glue('wrote {out_path}'))
