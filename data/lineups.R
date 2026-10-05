### Optimal lineups and all-star teams
### Requires config.R to be sourced first

slot_order <- c('QB', 'RB', 'WR', 'TE', 'FLEX', 'K', 'D/ST')

### Best possible lineup from a data frame of players (needs player_id, position and points)
best_lineup <- function(df) {
  df <- arrange(df, desc(points))

  core <- map_dfr(names(lineup_counts), ~{
    df %>%
      filter(position == .x) %>%
      slice_head(n = lineup_counts[[.x]]) %>%
      mutate('slot' = .x)
  })

  flex <-
    df %>%
    filter(position %in% flex_positions, !player_id %in% core$player_id) %>%
    slice_head(n = n_flex) %>%
    mutate('slot' = 'FLEX')

  bind_rows(core, flex) %>%
    mutate('slot' = factor(slot, levels = slot_order)) %>%
    arrange(slot, desc(points)) %>%
    mutate('slot' = as.character(slot))
}

### Points a team could have scored with a perfect lineup, for every team-week
get_optimal_points <- function(player_weeks) {
  player_weeks %>%
    filter(lineup_slot != 'IR') %>%
    group_by(team_id, matchup_id) %>%
    group_modify(~tibble('optimal_points' = sum(best_lineup(.x)$points))) %>%
    ungroup()
}

### All-star team from whatever player-weeks are passed in (a single week or the whole season)
get_all_stars <- function(player_weeks, teams) {
  player_weeks %>%
    arrange(matchup_id) %>%
    group_by(player_id, player, position) %>%
    ### points last, since it replaces the player-week points used by started_points
    summarise('games' = n(),
              'started_points' = sum(points[starter]),
              'points' = sum(points),
              'pro_team_id' = last(pro_team_id),
              'team_id' = last(team_id)) %>%
    ungroup() %>%
    mutate('ppg' = points/games) %>%
    best_lineup() %>%
    left_join(select(teams, team_id, team), by = 'team_id')
}
