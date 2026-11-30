### gt tables and plots for the app. Also used by figures/weekly_summary.R to export PNGs.
### Every function takes plain data frames (see global.R) so it can be called outside of Shiny.

amber_pal <- function(n = 100) ggsci::rgb_material('amber', n = n)

apply_gt_style <- function(gt_tbl) {
  gt_tbl %>%
    tab_options(column_labels.font.size = 20,
                heading.title.font.size = 40,
                heading.subtitle.font.size = 40,
                heading.title.font.weight = 'bold',
                heading.subtitle.font.weight = 'bold',
                column_labels.font.weight = 'bold') %>%
    tab_style(style = cell_borders(sides = 'bottom', color = 'black', weight = px(3)),
              locations = cells_column_labels(columns = everything())) %>%
    cols_align(align = 'center', columns = everything())
}

### Heat map each column separately
heat <- function(gt_tbl, cols, domain = NULL, palette = amber_pal()) {
  for(col in cols) {
    gt_tbl <-
      data_color(gt_tbl,
                 columns = all_of(col),
                 fn = scales::col_numeric(palette, domain = domain),
                 autocolor_text = FALSE)
  }
  gt_tbl
}

show_logo <- function(gt_tbl, cols, height = 40) {
  text_transform(gt_tbl,
                 locations = cells_body(columns = all_of(cols)),
                 fn = function(x) web_image(url = x, height = height))
}

### ESPN pro team ids -> abbreviations used in ESPN's logo urls
pro_team_abbr <-
  c('1' = 'atl', '2' = 'buf', '3' = 'chi', '4' = 'cin', '5' = 'cle', '6' = 'dal', '7' = 'den', '8' = 'det',
    '9' = 'gb', '10' = 'ten', '11' = 'ind', '12' = 'kc', '13' = 'lv', '14' = 'lar', '15' = 'mia', '16' = 'min',
    '17' = 'ne', '18' = 'no', '19' = 'nyg', '20' = 'nyj', '21' = 'phi', '22' = 'ari', '23' = 'pit', '24' = 'lac',
    '25' = 'sf', '26' = 'sea', '27' = 'tb', '28' = 'wsh', '29' = 'car', '30' = 'jax', '33' = 'bal', '34' = 'hou')

### Headshot for players, NFL team logo for defenses
player_image <- function(player_id, position, pro_team_id) {
  ifelse(position == 'D/ST',
         paste0('https://a.espncdn.com/i/teamlogos/nfl/500/', unname(pro_team_abbr[as.character(pro_team_id)]), '.png'),
         paste0('https://a.espncdn.com/i/headshots/nfl/players/full/', player_id, '.png'))
}

fmt_chg <- function(x) {
  ifelse(is.na(x), '---', paste0(ifelse(x >= 0, '+', ''), formatC(100 * x, digits = 1, format = 'f'), '%'))
}

### Color a change column. `good` is the direction that is an improvement (1 = up, -1 = down)
color_chg <- function(gt_tbl, col, chg, good = 1) {
  gt_tbl %>%
    tab_style(style = cell_text(color = 'seagreen', weight = 'bold'),
              locations = cells_body(columns = all_of(col), rows = good * chg > 0)) %>%
    tab_style(style = cell_text(color = 'red', weight = 'bold'),
              locations = cells_body(columns = all_of(col), rows = good * chg < 0))
}

### Draws a line under the last playoff spot
playoff_line <- function(gt_tbl) {
  tab_style(gt_tbl,
            style = cell_borders(sides = 'bottom', color = 'black', weight = px(3)),
            locations = cells_body(rows = config$n_playoff_teams, columns = everything()))
}

### Describes what a set of simulated odds is based on: a finished week, or a week still in progress
odds_label <- function(current_odds) {
  live_week <- current_odds$live_week[1]
  if(is.na(live_week)) {
    glue('After Week {current_odds$as_of_week[1]}')
  } else {
    glue('Live: Week {live_week} in progress')
  }
}

### Stats tab ---------------------------------------------------------------------------------------------

make_standings_table <- function(exp_standings, current_odds, season) {
  odds <-
    current_odds %>%
    select(team_id, mean_pts, mean_wins, playoffs, champ, last_place)

  df <-
    exp_standings %>%
    left_join(odds, by = 'team_id') %>%
    transmute(logo, 'team_seed' = paste0(team, ' (', rank, ')'), win, loss, exp_win, exp_loss,
              avg_points, points_for, mean_pts, mean_wins, playoffs, champ, last_place)

  gt(df) %>%
    show_logo('logo') %>%
    fmt_number(columns = c(win, loss), decimals = 1, drop_trailing_zeros = T) %>%
    fmt_number(columns = c(exp_win, exp_loss, mean_wins), decimals = 1) %>%
    fmt_number(columns = c(avg_points, points_for), decimals = 1, sep_mark = '') %>%
    fmt_number(columns = mean_pts, decimals = 0, sep_mark = '') %>%
    fmt_percent(columns = c(playoffs, champ, last_place), decimals = 1) %>%
    heat(c('win', 'exp_win', 'avg_points', 'points_for', 'mean_pts', 'mean_wins')) %>%
    heat(c('loss', 'exp_loss'), palette = rev(amber_pal())) %>%
    heat(c('playoffs', 'champ', 'last_place'), domain = c(0, 1)) %>%
    playoff_line() %>%
    tab_style(style = cell_borders(sides = 'right', color = 'black', weight = px(3)),
              locations = cells_body(columns = c(team_seed, loss, exp_loss, points_for))) %>%
    tab_spanner(label = 'Record', columns = c(win, loss)) %>%
    tab_spanner(label = 'Expected Record', id = 'exp', columns = c(exp_win, exp_loss)) %>%
    tab_spanner(label = 'Points', columns = c(avg_points, points_for)) %>%
    tab_spanner(label = 'Season Simulations', id = 'sims', columns = c(mean_pts, mean_wins, playoffs, champ, last_place)) %>%
    cols_label(logo = '', team_seed = 'Team (Seed)', win = 'Wins', loss = 'Losses', exp_win = 'Wins', exp_loss = 'Losses',
               avg_points = 'Pts/Game', points_for = 'Total', mean_pts = 'Avg. Points', mean_wins = 'Avg. Wins',
               playoffs = 'Playoffs', champ = 'Champion', last_place = 'Last') %>%
    tab_header(title = md(glue('**{config$league_name} Advanced Stats Table**')),
               subtitle = md(glue('**{season} Season  •  Simulations {odds_label(current_odds)}**'))) %>%
    tab_footnote(footnote = 'Record if each week were played against all other teams.',
                 locations = cells_column_spanners(spanners = 'exp')) %>%
    tab_footnote(footnote = glue('Based on {format(config$nsims, big.mark = ",")} simulated seasons. Last = finishing last place.'),
                 locations = cells_column_spanners(spanners = 'sims')) %>%
    apply_gt_style()
}

make_position_table <- function(team_points, teams, season) {
  df <-
    team_points %>%
    filter(complete) %>%
    group_by(team_id) %>%
    ### efficiency first, before total_points is replaced by its mean
    summarise('efficiency' = sum(total_points)/sum(optimal_points),
              across(c(pts_QB, pts_RB, pts_WR, pts_TE, pts_K, pts_DST, bench_points, total_points), mean)) %>%
    left_join(select(teams, team_id, team, logo), by = 'team_id') %>%
    arrange(desc(total_points)) %>%
    select(logo, team, total_points, starts_with('pts_'), bench_points, efficiency)

  gt(df) %>%
    show_logo('logo') %>%
    fmt_number(columns = -c(logo, team, efficiency), decimals = 1, sep_mark = '') %>%
    fmt_percent(columns = efficiency, decimals = 1) %>%
    heat(setdiff(names(df), c('logo', 'team', 'bench_points'))) %>%
    tab_style(style = cell_borders(sides = 'right', color = 'black', weight = px(3)),
              locations = cells_body(columns = c(team, total_points, pts_DST, bench_points))) %>%
    cols_label(logo = '', team = 'Team', total_points = 'Total', pts_QB = 'QB', pts_RB = 'RB', pts_WR = 'WR',
               pts_TE = 'TE', pts_K = 'K', pts_DST = 'D/ST', bench_points = 'Bench',
               efficiency = 'Lineup Eff.') %>%
    tab_spanner(label = 'Starters (avg points per week)', columns = c(total_points, starts_with('pts_'))) %>%
    tab_header(title = md('**Scoring by Position**'),
               subtitle = md(glue('**{season} Season**'))) %>%
    tab_footnote(footnote = 'FLEX points count at the player\'s position. Lineup Eff. = points scored as a share of the best possible lineup.',
                 placement = 'left') %>%
    apply_gt_style()
}

make_weekly_scores_table <- function(team_points, teams, season) {
  tp <-
    team_points %>%
    filter(complete) %>%
    mutate('result' = case_when(total_points > opp_points ~ 'W',
                                total_points < opp_points ~ 'L',
                                TRUE ~ 'T'))

  weeks <- sort(unique(tp$matchup_id))
  wk_cols <- paste0('wk', weeks)

  pts <-
    tp %>%
    select(team_id, matchup_id, total_points) %>%
    pivot_wider(names_from = matchup_id, values_from = total_points, names_prefix = 'wk')

  res <-
    tp %>%
    select(team_id, matchup_id, result) %>%
    pivot_wider(names_from = matchup_id, values_from = result, names_prefix = 'wk')

  summary_stats <-
    tp %>%
    group_by(team_id) %>%
    summarise('avg' = mean(total_points), 'sd' = sd(total_points), 'high' = max(total_points), 'low' = min(total_points))

  df <-
    pts %>%
    left_join(summary_stats, by = 'team_id') %>%
    left_join(select(teams, team_id, team, logo), by = 'team_id') %>%
    arrange(desc(avg))

  ### Results in the same row order as the table, for the W/L markers
  res <- res[match(df$team_id, res$team_id), ]

  tbl <-
    df %>%
    select(logo, team, all_of(wk_cols), avg, sd, high, low) %>%
    gt() %>%
    show_logo('logo') %>%
    fmt_number(columns = c(all_of(wk_cols), avg, sd, high, low), decimals = 1, sep_mark = '') %>%
    data_color(columns = all_of(wk_cols),
               fn = scales::col_numeric(amber_pal(), domain = range(tp$total_points)),
               autocolor_text = FALSE) %>%
    heat('avg') %>%
    tab_style(style = cell_borders(sides = 'right', color = 'black', weight = px(3)),
              locations = cells_body(columns = c(team, all_of(wk_cols[length(wk_cols)]), avg))) %>%
    cols_label(.list = c(list('logo' = '', 'team' = 'Team'),
                         setNames(as.list(paste('Wk', weeks)), wk_cols),
                         list('avg' = 'Avg', 'sd' = 'Std Dev', 'high' = 'High', 'low' = 'Low'))) %>%
    tab_spanner(label = 'Points by Week', columns = all_of(wk_cols)) %>%
    tab_spanner(label = 'Season', columns = c(avg, sd, high, low)) %>%
    tab_header(title = md('**Weekly Scores**'),
               subtitle = md(glue('**{season} Season**'))) %>%
    tab_footnote(footnote = 'W/L = result of that week\'s matchup. Std Dev = how consistent a team\'s scoring is (lower is steadier).',
                 placement = 'left')

  ### Mark each week's result next to the score
  ### gt runs fn at render time, so each week's results must be bound in their own closure
  mark_results <- function(results) {
    force(results)
    function(x) {
      colors <- case_when(results == 'W' ~ '#1b5e20', results == 'L' ~ '#b71c1c', TRUE ~ '#555555')
      ifelse(is.na(results), x,
             paste0(x, ' <span style="font-size:13px; font-weight:bold; color:', colors, '">', results, '</span>'))
    }
  }
  for(i in seq_along(wk_cols)) {
    tbl <-
      text_transform(tbl,
                     locations = cells_body(columns = all_of(wk_cols[i])),
                     fn = mark_results(res[[wk_cols[i]]]))
  }

  apply_gt_style(tbl)
}

make_whatif_table <- function(team_points, teams, exp_standings, season) {
  tp <- filter(team_points, complete, matchup_id <= config$reg_season_weeks)
  n_games <- n_distinct(tp$matchup_id)

  wins <-
    crossing('team_id' = teams$team_id, 'sched_id' = teams$team_id) %>%
    left_join(select(tp, team_id, matchup_id, 'pts' = total_points), by = 'team_id', relationship = 'many-to-many') %>%
    left_join(select(tp, 'sched_id' = team_id, matchup_id, 's_opp' = opp_id, 's_pts' = total_points, 's_opp_pts' = opp_points),
              by = c('sched_id', 'matchup_id')) %>%
    ### Facing a schedule where that team played you means you play them
    mutate('opp_pts' = ifelse(s_opp == team_id, s_pts, s_opp_pts)) %>%
    group_by(team_id, sched_id) %>%
    summarise('wins' = sum(pts > opp_pts) + 0.5 * sum(pts == opp_pts)) %>%
    ungroup() %>%
    left_join(select(teams, 'sched_id' = team_id, 'sched' = abbreviation), by = 'sched_id') %>%
    select(-sched_id) %>%
    pivot_wider(names_from = sched, values_from = wins) %>%
    left_join(select(teams, team_id, team, logo, abbreviation), by = 'team_id') %>%
    ### Same order for rows and columns (current standings), so a team's actual schedule is the diagonal
    arrange(match(team_id, exp_standings$team_id))

  fmt_record <- function(x) {
    num <- function(v) ifelse(v %% 1 == 0, as.character(v), sprintf('%.1f', v))
    paste0(num(x), '-', num(n_games - x))
  }

  tbl <-
    wins %>%
    select(logo, team, all_of(wins$abbreviation)) %>%
    gt() %>%
    show_logo('logo') %>%
    fmt(columns = all_of(wins$abbreviation), fns = fmt_record) %>%
    data_color(columns = all_of(wins$abbreviation),
               fn = scales::col_numeric(c('#ff0033', '#fdb863', 'white', '#a1d99b', '#00a65a'), domain = c(0, n_games)),
               autocolor_text = TRUE) %>%
    cols_label(.list = c(list('logo' = '', 'team' = 'Team'), setNames(as.list(wins$team), wins$abbreviation))) %>%
    cols_width(logo ~ px(50), team ~ px(210), -c(logo, team) ~ px(100)) %>%
    tab_spanner(label = 'vs. This Team\'s Schedule', columns = all_of(wins$abbreviation)) %>%
    tab_header(title = md('**Record vs. Each Team\'s Schedule**'),
               subtitle = md(glue('**{season} Season**'))) %>%
    tab_footnote(footnote = 'Each row is a team; each column is whose schedule they play. Boxed = actual schedule.',
                 placement = 'left')

  for(i in seq_len(nrow(wins))) {
    tbl <-
      tab_style(tbl,
                style = cell_borders(sides = 'all', color = 'black', weight = px(3)),
                locations = cells_body(columns = all_of(wins$abbreviation[i]), rows = i))
  }

  apply_gt_style(tbl) %>%
    tab_options(column_labels.font.size = 15)
}

### Season Simulations tab -----------------------------------------------------------------------------------

make_odds_table <- function(current_odds, team_strength, exp_standings, teams, season) {
  df <-
    current_odds %>%
    left_join(select(team_strength, team_id, mu), by = 'team_id') %>%
    left_join(select(exp_standings, team_id, win, loss), by = 'team_id') %>%
    left_join(select(teams, team_id, logo), by = 'team_id') %>%
    arrange(desc(playoffs), desc(champ)) %>%
    mutate('rank' = row_number(),
           'record' = paste0(replace_na(win, 0), '-', replace_na(loss, 0))) %>%
    select(rank, logo, team, record, mu, mean_wins, playoffs, last_place, champ)

  gt(df) %>%
    show_logo('logo') %>%
    fmt_number(columns = c(mu, mean_wins), decimals = 1, sep_mark = '') %>%
    fmt_percent(columns = c(playoffs, last_place, champ), decimals = 1) %>%
    sub_missing(columns = everything(), missing_text = '---') %>%
    heat(c('mu', 'mean_wins')) %>%
    heat(c('playoffs', 'last_place', 'champ'), domain = c(0, 1)) %>%
    tab_style(style = cell_borders(sides = 'right', color = 'black', weight = px(3)),
              locations = cells_body(columns = c(record, mean_wins))) %>%
    cols_label(rank = '#', logo = '', team = 'Team', record = 'W-L', mu = 'Proj. Pts/Game', mean_wins = 'Proj. Wins',
               playoffs = 'Playoffs', last_place = 'Last Place', champ = 'Champion') %>%
    tab_header(title = md('**Playoff Odds**'),
               subtitle = md(glue('**{season} Season  •  {odds_label(current_odds)}**'))) %>%
    apply_gt_style()
}

### Playoff, champion and last place odds over time, one panel per team (after Luke's league odds chart).
### `snapshots` are the saved live odds from games in progress, drawn as hollow points between the weeks
### played according to how far through the week the games were.
make_odds_plot <- function(historical_odds, teams, snapshots = NULL) {
  type_labels <- c('playoffs' = 'Playoffs', 'champ' = 'Champion', 'last_place' = 'Last Place')

  df <-
    historical_odds %>%
    transmute(team_id, 'x' = as_of_week, playoffs, champ, last_place, 'live' = FALSE)

  has_live <- !is.null(snapshots) && nrow(snapshots) > 0
  if(has_live) {
    df <-
      bind_rows(df,
                snapshots %>%
                  transmute(team_id, 'x' = as_of_week + week_progress, playoffs, champ, last_place, 'live' = TRUE))
  }

  ### Panels ordered by current playoff odds
  latest <- filter(historical_odds, as_of_week == max(as_of_week))
  panel_order <- teams$team[match(latest$team_id[order(-latest$playoffs)], teams$team_id)]

  df <-
    df %>%
    pivot_longer(cols = c(playoffs, champ, last_place), names_to = 'type', values_to = 'odds') %>%
    left_join(select(teams, team_id, team), by = 'team_id') %>%
    mutate('team' = factor(team, levels = panel_order),
           'type' = factor(type_labels[type], levels = type_labels)) %>%
    arrange(team, type, x)

  ggplot(df, aes(x = x, y = odds, color = type)) +
    facet_wrap(~team, ncol = 4) +
    geom_line(linewidth = 1.2) +
    geom_point(aes(shape = live), size = 2, stroke = 1.1, fill = 'white') +
    scale_shape_manual(values = c('FALSE' = 19, 'TRUE' = 21), guide = 'none') +
    scale_color_manual(values = c('Playoffs' = 'seagreen', 'Champion' = '#f0a30a', 'Last Place' = 'firebrick')) +
    scale_x_continuous(breaks = seq(0, ceiling(max(df$x)), 2)) +
    scale_y_continuous(labels = scales::percent, limits = c(0, 1)) +
    labs(x = 'Weeks Played',
         y = 'Odds',
         color = NULL,
         title = 'League Odds Over Time',
         subtitle = ifelse(has_live,
                           'Hollow points = live updates while games are in progress',
                           'Updated after each completed week')) +
    theme(legend.position = 'bottom',
          legend.text = element_text(size = 14),
          axis.text = element_text(size = 11),
          strip.text = element_text(size = 12, face = 'bold'))
}

### Dumbbell chart of how this week's result moves each team's playoff and last place odds
### (after Luke's leverage chart). Wrap in plotly::ggplotly(p, tooltip = 'text') for hover details.
make_leverage_plot <- function(leverage, week) {
  event_labels <- c('playoffs' = 'Make Playoffs', 'ferry' = 'Finish Last')
  odds_names <- c('playoffs' = 'Playoff Odds', 'ferry' = 'Last Place Odds')
  pct <- function(x) sprintf('%0.1f%%', 100 * x)

  long <-
    leverage %>%
    ### Need enough simulated wins and losses for the conditional odds to be meaningful
    filter(n_W >= 50, n_L >= 50) %>%
    select(-n_W, -n_L) %>%
    pivot_longer(cols = c(ends_with('_L', ignore.case = F), ends_with('_W', ignore.case = F), ends_with('_baseline')),
                 names_to = c('event', 'win_loss'),
                 values_to = 'prob',
                 names_sep = '_') %>%
    ### Positive leverage = winning helps (for last place, winning lowers the odds)
    mutate('leverage' = ifelse(event == 'playoffs', playoff_leverage, -last_place_leverage),
           'label' = glue('{team} ({sprintf("%0.1f", 100 * leverage)}%)'),
           'odds_name' = odds_names[event],
           'text' = case_when(win_loss == 'W' ~ glue('{odds_name} w/ Win: {pct(prob)}'),
                              win_loss == 'L' ~ glue('{odds_name} w/ Loss: {pct(prob)}'),
                              T ~ paste(glue('Current {odds_name}: {pct(prob)}'),
                                        glue('Matchup Win Probability: {pct(win_prob)}'),
                                        sep = '\n')),
           'win_loss' = factor(win_loss, levels = c('baseline', 'L', 'W')),
           'event' = factor(event_labels[event], levels = event_labels))

  if(nrow(long) == 0) {
    return(ggplot() +
             annotate('text', x = 0, y = 0, size = 8, label = 'Every matchup this week is already decided.') +
             theme_void())
  }

  n_hidden <- nrow(leverage) - n_distinct(long$team)
  caption <- if(n_hidden > 0) glue('{n_hidden} team(s) hidden: their matchup is already decided, so there is no meaningful "if they lose" or "if they win" odds.') else NULL

  ggplot(long, aes(x = prob, y = forcats::fct_reorder(label, leverage))) +
    facet_wrap(~event, ncol = 1, scales = 'free_y') +
    geom_line(aes(group = label)) +
    geom_point(aes(color = win_loss, alpha = win_loss, text = text), size = 4) +
    scale_x_continuous(limits = c(0, 1), labels = scales::percent) +
    scale_color_manual(values = c('darkgrey', 'red', 'seagreen'), labels = c('Current', 'Loss', 'Win')) +
    scale_alpha_manual(values = c(0.6, 1, 1), guide = 'none') +
    labs(x = 'Probability',
         y = '',
         title = glue('Week {week} Leverage: Playoffs + Last Place'),
         subtitle = 'Grey = current odds, red = if they lose, green = if they win. Teams sorted by swing (shown in label).',
         caption = caption) +
    theme(legend.position = 'none',
          axis.title = element_text(size = 16),
          axis.text = element_text(size = 13),
          strip.text = element_text(size = 15, face = 'bold'),
          plot.title = element_text(hjust = 0.5, size = 22),
          plot.subtitle = element_text(hjust = 0.5, size = 12))
}

### Ridge histograms of simulated final regular season wins (after Luke's distribution of wins chart).
### `win_counts` has team_id, wins and n (number of simulated seasons ending with that many wins).
make_win_dist_plot <- function(win_counts, teams, current_odds) {
  ### Highest projected wins on top
  team_order <- current_odds$team[order(current_odds$mean_wins)]
  n_sims <- sum(win_counts$n[win_counts$team_id == win_counts$team_id[1]])

  df <-
    win_counts %>%
    left_join(select(teams, team_id, team), by = 'team_id') %>%
    uncount(n) %>%
    mutate('team' = factor(team, levels = team_order))

  pal <- setNames(ggsci::pal_d3('category20')(nrow(teams)), teams$team)

  ggplot(df, aes(x = wins, y = team, fill = team)) +
    ggridges::geom_density_ridges(stat = 'binline', scale = 0.7, binwidth = 1, boundary = -0.5, rel_min_height = 0.02) +
    scale_fill_manual(values = pal) +
    scale_x_continuous(breaks = 0:config$reg_season_weeks) +
    scale_y_discrete(expand = expansion(add = c(0.3, 1.2))) +
    labs(x = '# of Wins',
         y = '',
         title = 'Distribution of Wins',
         subtitle = glue('Across {format(n_sims, big.mark = ",")} season simulations')) +
    theme(legend.position = 'none',
          axis.text = element_text(size = 13))
}

### Weekly Summary tab ------------------------------------------------------------------------------------

make_scoreboard_table <- function(team_points, teams, week, season, schedule = NULL, close_thresh_pct = 0.03) {
  df <-
    team_points %>%
    filter(matchup_id == week) %>%
    mutate('score' = coalesce(total_points, live_points))

  in_progress <- any(!df$complete)

  games <-
    df %>%
    filter(team_id < opp_id) %>%
    left_join(select(df, 'opp_id' = team_id, 'opp_score' = score), by = 'opp_id') %>%
    mutate('win_id' = ifelse(score >= opp_score, team_id, opp_id),
           'los_id' = ifelse(score >= opp_score, opp_id, team_id),
           'win_score' = pmax(score, opp_score),
           'los_score' = pmin(score, opp_score),
           'margin' = win_score - los_score,
           'close_game' = margin/((win_score + los_score)/2) <= close_thresh_pct) %>%
    left_join(select(teams, 'win_id' = team_id, 'win_team' = team, 'logo_win' = logo), by = 'win_id') %>%
    left_join(select(teams, 'los_id' = team_id, 'los_team' = team, 'logo_los' = logo), by = 'los_id') %>%
    arrange(margin)

  score_range <- range(c(games$win_score, games$los_score))

  ### ESPN's live win probability for the leading team, while a week is in progress
  wp_week <- if(is.null(schedule)) NULL else filter(schedule, matchup_id == week)
  has_wp <- in_progress && !is.null(wp_week) && any(!is.na(wp_week$home_win_prob))
  cols <- c('logo_win', 'win_team', 'win_score', 'los_score', 'los_team', 'logo_los', 'margin')
  if(has_wp) {
    games <-
      games %>%
      left_join(select(wp_week, game_id, home_team_id, home_win_prob), by = 'game_id') %>%
      mutate('leader_wp' = ifelse(win_id == home_team_id, home_win_prob, 1 - home_win_prob))
    cols <- c(cols, 'leader_wp')
  }

  tbl <-
    gt(select(games, all_of(cols))) %>%
    show_logo(c('logo_win', 'logo_los'), height = 50) %>%
    fmt_number(columns = c(win_score, los_score, margin), decimals = 1, sep_mark = '') %>%
    data_color(columns = c(win_score, los_score),
               fn = scales::col_numeric(palette = amber_pal(), domain = score_range),
               autocolor_text = FALSE) %>%
    tab_style(style = cell_fill(color = 'lightgreen'),
              locations = cells_body(columns = c(logo_win, win_team, win_score))) %>%
    tab_style(style = cell_fill(color = 'pink'),
              locations = cells_body(columns = c(los_score, los_team, logo_los))) %>%
    tab_style(style = cell_fill(color = '#fff3cd'),
              locations = cells_body(columns = margin, rows = games$close_game)) %>%
    tab_style(style = cell_text(weight = 'bold', color = 'darkorange'),
              locations = cells_body(columns = margin, rows = games$close_game)) %>%
    tab_style(style = cell_borders(sides = 'right', color = 'black', weight = px(3)),
              locations = cells_body(columns = c(logo_los, win_score, margin))) %>%
    cols_label(logo_win = '',
               win_team = ifelse(in_progress, '\U0001F4C8 Leader', '\U0001F3C6 Winner'),
               win_score = '',
               margin = 'Margin',
               los_score = '',
               los_team = ifelse(in_progress, 'Trailing', 'Loser'),
               logo_los = '') %>%
    tab_header(title = md('**Week Results**'),
               subtitle = md(glue('**Week {week}  •  {season} Season{ifelse(in_progress, "  •  In Progress", "")}**'))) %>%
    tab_footnote(footnote = 'Sorted by margin (closest games first). Highlighted margin = within 3% of avg score.',
                 placement = 'left')

  if(has_wp) {
    tbl <-
      tbl %>%
      fmt_percent(columns = leader_wp, decimals = 0) %>%
      data_color(columns = leader_wp,
                 fn = scales::col_numeric(palette = amber_pal(), domain = c(0, 1)),
                 autocolor_text = FALSE) %>%
      cols_label(leader_wp = 'Leader Win Prob.') %>%
      tab_footnote(footnote = 'Win probability is ESPN\'s live estimate, which accounts for players still to play.',
                   placement = 'left')
  }
  apply_gt_style(tbl)
}

make_week_standings_table <- function(team_points, historical_odds, teams, week, season) {
  as_of_max <- max(historical_odds$as_of_week)
  cur_week <- min(week, as_of_max)

  curr <- filter(historical_odds, as_of_week == cur_week)
  prev <- filter(historical_odds, as_of_week == max(cur_week - 1, 0))

  thru_week <-
    team_points %>%
    filter(complete, matchup_id <= min(week, config$reg_season_weeks)) %>%
    group_by(team_id) %>%
    summarise('record' = paste0(sum(total_points > opp_points), '-', sum(total_points < opp_points)),
              'points_for' = sum(total_points))

  this_week <-
    team_points %>%
    filter(matchup_id == week) %>%
    transmute(team_id, 'week_points' = coalesce(total_points, live_points))

  df <-
    curr %>%
    select(team_id, 'playoff_prob' = playoffs, 'ferry_prob' = last_place, 'champ_prob' = champ) %>%
    left_join(select(prev, team_id, 'prev_playoff' = playoffs, 'prev_ferry' = last_place), by = 'team_id') %>%
    left_join(thru_week, by = 'team_id') %>%
    left_join(this_week, by = 'team_id') %>%
    left_join(select(teams, team_id, team, logo), by = 'team_id') %>%
    arrange(desc(playoff_prob), desc(champ_prob)) %>%
    mutate('rank' = row_number(),
           'playoff_chg' = playoff_prob - prev_playoff,
           'ferry_chg' = ferry_prob - prev_ferry,
           'playoff_chg_label' = fmt_chg(playoff_chg),
           'ferry_chg_label' = fmt_chg(ferry_chg),
           'record' = replace_na(record, '0-0'))

  gt(select(df, rank, logo, team, record, points_for, week_points, playoff_prob, playoff_chg_label, ferry_prob,
            ferry_chg_label, champ_prob)) %>%
    show_logo('logo') %>%
    fmt_number(columns = c(points_for, week_points), decimals = 1, sep_mark = '') %>%
    fmt_percent(columns = c(playoff_prob, ferry_prob, champ_prob), decimals = 1) %>%
    sub_missing(columns = everything(), missing_text = '---') %>%
    heat(c('points_for', 'week_points')) %>%
    heat(c('playoff_prob', 'ferry_prob', 'champ_prob'), domain = c(0, 1)) %>%
    color_chg('playoff_chg_label', df$playoff_chg, good = 1) %>%
    color_chg('ferry_chg_label', df$ferry_chg, good = -1) %>%
    tab_style(style = cell_borders(sides = 'right', color = 'black', weight = px(3)),
              locations = cells_body(columns = c(record, week_points, champ_prob))) %>%
    tab_spanner(label = 'Points', columns = c(points_for, week_points)) %>%
    tab_spanner(label = 'Season Simulations', columns = c(playoff_prob, playoff_chg_label, ferry_prob, ferry_chg_label, champ_prob)) %>%
    cols_label(rank = '#', logo = '', team = 'Team', record = 'W-L', points_for = 'Season', week_points = glue('Wk {week}'),
               playoff_prob = 'Playoffs', playoff_chg_label = 'Δ', ferry_prob = 'Last', ferry_chg_label = 'Δ',
               champ_prob = 'Champion') %>%
    tab_header(title = md('**Standings & Odds**'),
               subtitle = md(glue('**Week {week}  •  {season} Season**'))) %>%
    tab_footnote(footnote = glue('Δ = change in odds vs. after week {max(cur_week - 1, 0)}. Odds shown are after week {cur_week}.'),
                 placement = 'left') %>%
    apply_gt_style()
}

### Table of individual player performances. `df` needs player_id, player, position, pro_team_id, team_id, points
player_table <- function(df, teams) {
  df %>%
    left_join(select(teams, team_id, 'team' = team, 'logo' = logo), by = 'team_id') %>%
    mutate('image' = player_image(player_id, position, pro_team_id))
}

make_top_performers_table <- function(player_weeks, teams, week, season, top_n = 10) {
  ### player_weeks has its own `week` column, so don't refer to the argument by name inside filter()
  wk <- week

  df <-
    player_weeks %>%
    filter(matchup_id == wk, lineup_slot != 'IR') %>%
    arrange(desc(points)) %>%
    slice_head(n = top_n) %>%
    player_table(teams) %>%
    mutate('status' = ifelse(starter, 'Started', 'Bench'),
           'vs_proj' = points - proj_points) %>%
    select(image, player, position, logo, team, status, points, proj_points, vs_proj)

  gt(df) %>%
    show_logo('image', height = 50) %>%
    show_logo('logo', height = 40) %>%
    fmt_number(columns = c(points, proj_points), decimals = 1, sep_mark = '') %>%
    fmt_number(columns = vs_proj, decimals = 1, force_sign = T) %>%
    heat('points') %>%
    tab_style(style = cell_text(color = 'firebrick', weight = 'bold'),
              locations = cells_body(columns = status, rows = status == 'Bench')) %>%
    tab_style(style = cell_borders(sides = 'right', color = 'black', weight = px(3)),
              locations = cells_body(columns = c(team, status))) %>%
    cols_label(image = '', player = 'Player', position = 'Pos', logo = '', team = 'Team', status = '',
               points = 'Points', proj_points = 'ESPN Proj.', vs_proj = '+/-') %>%
    tab_header(title = md('**Top Performances**'),
               subtitle = md(glue('**Week {week}  •  {season} Season**'))) %>%
    apply_gt_style()
}

### MVPs tab ------------------------------------------------------------------------------------------------

make_all_stars_table <- function(all_stars, teams, week = NA, season) {
  ### Not used by name inside filter(), where `week` would refer to the column
  wk <- week
  season_scope <- is.na(wk)
  title <- ifelse(season_scope, glue('{season} Fantasy All-Stars'), glue('Week {wk} Fantasy All-Stars'))
  tier_names <- c('First Team', 'Second Team', 'Third Team')

  base <-
    all_stars %>%
    filter(if(is.na(wk)) is.na(.data$week) else .data$week == wk) %>%
    left_join(select(teams, team_id, 'logo' = logo), by = 'team_id') %>%
    mutate('image' = player_image(player_id, position, pro_team_id))

  cols <- c('slot', 'player', 'image', 'team', 'logo', 'points', if(season_scope) 'ppg')
  labels <- c('slot' = 'Position', 'player' = 'Player', 'image' = '', 'team' = 'Team', 'logo' = '', 'points' = 'Points', 'ppg' = 'PPG')

  ### One block of columns per team, side by side
  df <-
    map(1:3, ~{
      d <- select(filter(base, tier == .x), all_of(cols))
      names(d) <- paste0(names(d), '_', .x)
      d
    }) %>%
    bind_cols()

  tbl <-
    gt(df) %>%
    heat(paste0('points_', 1:3), domain = range(base$points)) %>%
    fmt_number(columns = c(starts_with('points_'), any_of(paste0('ppg_', 1:3))), decimals = 1, sep_mark = '') %>%
    cols_label(.list = as.list(setNames(labels[rep(cols, 3)], paste0(rep(cols, 3), '_', rep(1:3, each = length(cols))))))

  for(i in 1:3) {
    tbl <-
      tbl %>%
      show_logo(paste0(c('image', 'logo'), '_', i), height = 40) %>%
      tab_spanner(label = tier_names[i], columns = ends_with(paste0('_', i))) %>%
      tab_style(style = cell_text(weight = 'bold'),
                locations = cells_body(columns = paste0('slot_', i))) %>%
      tab_style(style = cell_borders(sides = 'right', color = 'black', weight = px(3)),
                locations = cells_body(columns = paste0(cols[length(cols)], '_', i)))
  }

  tbl %>%
    tab_header(title = md(glue('**{title}**'))) %>%
    tab_footnote(footnote = 'Ranked within position by total points, whether started or not (FLEX is not a separate position). Team = most recent team to roster the player.',
                 placement = 'left') %>%
    apply_gt_style() %>%
    cols_width(starts_with('slot_') ~ px(68),
               starts_with('player_') ~ px(125),
               starts_with('image_') ~ px(45),
               starts_with('team_') ~ px(135),
               starts_with('logo_') ~ px(45),
               starts_with('points_') ~ px(50),
               starts_with('ppg_') ~ px(45)) %>%
    tab_options(table.font.size = px(13),
                column_labels.font.size = 14,
                heading.title.font.size = 32)
}

make_best_games_table <- function(player_weeks, teams, season, top_n = 15) {
  df <-
    player_weeks %>%
    filter(lineup_slot != 'IR') %>%
    arrange(desc(points)) %>%
    slice_head(n = top_n) %>%
    player_table(teams) %>%
    mutate('status' = ifelse(starter, 'Started', 'Bench')) %>%
    select(image, player, position, logo, team, matchup_id, status, points)

  gt(df) %>%
    show_logo('image', height = 50) %>%
    show_logo('logo', height = 40) %>%
    fmt_number(columns = points, decimals = 1, sep_mark = '') %>%
    heat('points') %>%
    tab_style(style = cell_text(color = 'firebrick', weight = 'bold'),
              locations = cells_body(columns = status, rows = status == 'Bench')) %>%
    cols_label(image = '', player = 'Player', position = 'Pos', logo = '', team = 'Team', matchup_id = 'Week',
               status = '', points = 'Points') %>%
    tab_header(title = md('**Best Individual Games**'),
               subtitle = md(glue('**{season} Season**'))) %>%
    apply_gt_style()
}

make_position_leaders_table <- function(player_weeks, teams, pos, season, top_n = 10) {
  df <-
    player_weeks %>%
    filter(position == pos, lineup_slot != 'IR') %>%
    arrange(matchup_id) %>%
    group_by(player_id, player, position) %>%
    ### points last, since it replaces the player-week points used by the others
    summarise('games' = n(),
              'started_points' = sum(points[starter]),
              'best_game' = max(points),
              'points' = sum(points),
              'pro_team_id' = last(pro_team_id),
              'team_id' = last(team_id)) %>%
    ungroup() %>%
    mutate('ppg' = points/games) %>%
    arrange(desc(points)) %>%
    slice_head(n = top_n) %>%
    player_table(teams) %>%
    select(image, player, logo, team, games, points, ppg, started_points, best_game)

  gt(df) %>%
    show_logo('image', height = 50) %>%
    show_logo('logo', height = 40) %>%
    fmt_number(columns = c(points, ppg, started_points, best_game), decimals = 1, sep_mark = '') %>%
    heat(c('points', 'ppg')) %>%
    cols_label(image = '', player = 'Player', logo = '', team = 'Current Team', games = 'Games', points = 'Points',
               ppg = 'Pts/Game', started_points = 'Started Pts', best_game = 'Best Game') %>%
    tab_header(title = md(glue('**{pos} Leaders**')),
               subtitle = md(glue('**{season} Season**'))) %>%
    apply_gt_style()
}

make_efficiency_table <- function(team_points, teams, season) {
  tp <- filter(team_points, complete)

  worst <-
    tp %>%
    mutate('left_on_bench' = optimal_points - total_points) %>%
    group_by(team_id) %>%
    slice_max(left_on_bench, n = 1, with_ties = F) %>%
    ungroup() %>%
    select(team_id, 'worst_week' = matchup_id, 'worst_left' = left_on_bench)

  df <-
    tp %>%
    group_by(team_id) %>%
    summarise('actual' = sum(total_points),
              'optimal' = sum(optimal_points)) %>%
    mutate('left_on_bench' = optimal - actual,
           'efficiency' = actual/optimal) %>%
    left_join(worst, by = 'team_id') %>%
    left_join(select(teams, team_id, team, logo), by = 'team_id') %>%
    arrange(desc(efficiency)) %>%
    select(logo, team, actual, optimal, left_on_bench, efficiency, worst_week, worst_left)

  gt(df) %>%
    show_logo('logo') %>%
    fmt_number(columns = c(actual, optimal, left_on_bench, worst_left), decimals = 1, sep_mark = '') %>%
    fmt_percent(columns = efficiency, decimals = 1) %>%
    heat('efficiency') %>%
    heat('left_on_bench', palette = rev(amber_pal())) %>%
    tab_style(style = cell_borders(sides = 'right', color = 'black', weight = px(3)),
              locations = cells_body(columns = c(team, efficiency))) %>%
    cols_label(logo = '', team = 'Team', actual = 'Actual', optimal = 'Optimal', left_on_bench = 'Left on Bench',
               efficiency = 'Efficiency', worst_week = 'Week', worst_left = 'Points Lost') %>%
    tab_spanner(label = 'Season', columns = c(actual, optimal, left_on_bench, efficiency)) %>%
    tab_spanner(label = 'Worst Week', columns = c(worst_week, worst_left)) %>%
    tab_header(title = md('**Lineup Efficiency**'),
               subtitle = md(glue('**{season} Season**'))) %>%
    tab_footnote(footnote = 'Optimal = best possible lineup from each week\'s non-IR roster.', placement = 'left') %>%
    apply_gt_style()
}
