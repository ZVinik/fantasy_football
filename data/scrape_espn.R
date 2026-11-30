### Functions for scraping the ESPN fantasy football league API
### Requires config.R and helpers.R to be sourced first

get_teams <- function(season = config$season) {
  y <- robust_scrape(paste0(espn_url(season), '?view=mTeam'))
  teams <- jsonlite::flatten(y$teams)

  ### First names only: the data is committed to a public repo
  members <-
    tibble('owner_id' = y$members$id,
           'owner' = stripwhite(y$members$firstName))

  tibble('team_id' = teams$id,
         'team' = stripwhite(teams$name),
         'abbreviation' = teams$abbrev,
         'logo' = teams$logo,
         'owner_id' = map_chr(teams$owners, 1)) %>%
    left_join(members, by = 'owner_id') %>%
    select(-owner_id) %>%
    ### Logos uploaded to ESPN require a login to view, so use a default one (or override in config.R)
    mutate('logo' = ifelse(grepl('mystique-api', logo), config$fallback_logo, logo),
           'logo' = coalesce(unname(config$logo_overrides[as.character(team_id)]), logo))
}

### Starting value for one stat source from a player's stats data frame
### (statSourceId 0 = actual, 1 = projected)
stat_points <- function(stats, week, source) {
  if(is.null(stats) || length(stats) == 0) {
    return(NA_real_)
  }
  ix <- which(stats$scoringPeriodId == week & stats$statSourceId == source & stats$statSplitTypeId == 1)
  if(length(ix) == 0) {
    return(NA_real_)
  }
  stats$appliedTotal[ix[1]]
}

roster_to_tibble <- function(entries, team_id, matchup_id, week) {
  if(is.null(entries) || length(entries) == 0) {
    return(NULL)
  }
  ### Not named `player` to avoid being masked by the column of that name below
  info <- entries$playerPoolEntry$player
  proj <- map_dbl(info$stats, stat_points, week = week, source = 1)
  tibble('team_id' = team_id,
         'matchup_id' = matchup_id,
         'week' = week,
         'player_id' = entries$playerId,
         'player' = info$fullName,
         'position' = unname(position_map[as.character(info$defaultPositionId)]),
         'pro_team_id' = info$proTeamId,
         'lineup_slot_id' = entries$lineupSlotId,
         'points' = entries$playerPoolEntry$appliedStatTotal,
         'proj_points' = proj) %>%
    mutate('lineup_slot' = unname(lineup_slots[as.character(lineup_slot_id)]),
           'starter' = lineup_slot_id %in% starter_slots)
}

### Returns a list with the schedule and player-level points for one week
get_week <- function(week, season = config$season) {
  x <- robust_scrape(paste0(espn_url(season), '?scoringPeriodId=', week, '&view=mBoxscore&view=mMatchupScore&view=mRoster'))
  sched <- x$schedule
  ix <- which(sched$matchupPeriodId == week)

  schedule <-
    tibble('matchup_id' = week,
           'game_id' = sched$id[ix],
           'home_team_id' = sched$home$teamId[ix],
           'home_total_points' = sched$home$totalPoints[ix],
           'away_team_id' = sched$away$teamId[ix],
           'away_total_points' = sched$away$totalPoints[ix],
           'winner' = sched$winner[ix],
           ### Live fields only exist while a week is in progress (NA for finished and future weeks)
           'home_win_prob' = sched$home$winProbability[ix],
           'away_win_prob' = sched$away$winProbability[ix],
           'home_live_points' = sched$home$totalPointsLive[ix],
           'away_live_points' = sched$away$totalPointsLive[ix],
           'home_proj_live' = sched$home$totalProjectedPointsLive[ix],
           'away_proj_live' = sched$away$totalProjectedPointsLive[ix])

  players <-
    bind_rows(
      map2_dfr(ix, sched$home$teamId[ix], ~roster_to_tibble(sched$home$rosterForCurrentScoringPeriod$entries[[.x]], .y, week, week)),
      map2_dfr(ix, sched$away$teamId[ix], ~roster_to_tibble(sched$away$rosterForCurrentScoringPeriod$entries[[.x]], .y, week, week))
    )

  list('schedule' = schedule,
       'players' = players)
}

### Full regular season matchups (ids only), including weeks not yet played
get_full_schedule <- function(season = config$season) {
  x <- robust_scrape(paste0(espn_url(season), '?view=mMatchupScore'))
  sched <- x$schedule
  tibble('matchup_id' = sched$matchupPeriodId,
         'game_id' = sched$id,
         'home_team_id' = sched$home$teamId,
         'away_team_id' = sched$away$teamId)
}

get_current_week <- function(season = config$season) {
  y <- robust_scrape(paste0(espn_url(season), '?view=mSettings'))
  min(y$status$currentMatchupPeriod, config$reg_season_weeks + length(config$playoff_weeks))
}
