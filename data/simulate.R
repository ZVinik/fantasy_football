### Season simulation functions
### Requires config.R to be sourced first

### Weight on ESPN's projection, ramping down linearly as the season goes on
get_proj_weight <- function(as_of, sim = config$sim) {
  frac <- min(max(as_of, 0), sim$proj_ramp_weeks)/sim$proj_ramp_weeks
  sim$proj_weight_start + frac * (sim$proj_weight_end - sim$proj_weight_start)
}

### Team scoring model (mean per team, pooled sd) using only games completed through `as_of`.
### Team mean blends a shrunk season average with ESPN's projection for the current roster.
get_team_strength <- function(team_points, as_of, sim = config$sim) {
  proj_weight <- get_proj_weight(as_of, sim)

  played <-
    team_points %>%
    filter(complete, matchup_id <= min(as_of, config$reg_season_weeks))

  league_mu <- mean(played$total_points)

  by_team <-
    played %>%
    group_by(team_id) %>%
    summarise('n' = n(),
              'avg' = mean(total_points),
              'ss' = sum((total_points - mean(total_points))^2)) %>%
    ungroup()

  ### Pooled sd of weekly scores around each team's own mean, anchored to a prior early in the season
  df <- sum(by_team$n) - nrow(by_team)
  sigma <- sqrt((sum(by_team$ss) + sim$prior_df * sim$prior_sd^2)/(df + sim$prior_df))

  ### ESPN projection for the current roster, corrected for league-wide bias
  bias <- mean(played$total_points - played$proj_points)
  proj_week <- min(as_of + 1, max(team_points$matchup_id))

  by_team %>%
    left_join(filter(team_points, matchup_id == proj_week) %>% select(team_id, proj_points), by = 'team_id') %>%
    mutate('shrunk' = (n * avg + sim$k_shrink * league_mu)/(n + sim$k_shrink),
           'proj_mean' = proj_points + bias,
           'proj_weight' = proj_weight,
           'mu' = (1 - proj_weight) * shrunk + proj_weight * proj_mean,
           'sigma' = sigma,
           ### Uncertainty in each team's true mean
           'mean_sd' = sigma/sqrt(n + sim$k_shrink)) %>%
    select(team_id, n, avg, shrunk, proj_mean, proj_weight, mu, sigma, mean_sd)
}

### Simulates the rest of the regular season and the 4 team playoff.
### `schedule` is the full regular season schedule with points/complete filled in for played games.
### If `live`, games in the week after `as_of` that have ESPN win probabilities (the week in progress) are
### simulated from those instead of from team strength.
simulate_season <- function(schedule, strength, as_of, nsims = config$nsims, seed = 12, live = FALSE) {
  set.seed(seed)
  ids <- strength$team_id
  nt <- length(ids)
  sigma <- strength$sigma[1]

  games <-
    schedule %>%
    filter(matchup_id <= config$reg_season_weeks) %>%
    mutate('h' = match(home_team_id, ids),
           'a' = match(away_team_id, ids)) %>%
    arrange(matchup_id, game_id)

  ### Team strength for each simulated season
  mu_sim <- matrix(rnorm(nsims * nt, strength$mu, strength$mean_sd), nrow = nsims, byrow = T)

  wins <- matrix(0, nsims, nt)
  pts <- matrix(0, nsims, nt)
  win_next <- matrix(NA_real_, nsims, nt)

  for(g in seq_len(nrow(games))) {
    h <- games$h[g]
    a <- games$a[g]
    if(games$matchup_id[g] <= as_of & isTRUE(games$complete[g])) {
      hs <- rep(games$home_total_points[g], nsims)
      as <- rep(games$away_total_points[g], nsims)
    } else if(live & games$matchup_id[g] == as_of + 1 & isTRUE(!is.na(games$home_win_prob[g]))) {
      ### Game in progress: the winner comes from ESPN's live win probability and the scores from ESPN's
      ### projected finals, with noise that shrinks as the game finishes
      frac_left <-
        mean(pmax(0, c((games$home_proj_live[g] - games$home_live_points[g])/games$home_proj_live[g],
                       (games$away_proj_live[g] - games$away_live_points[g])/games$away_proj_live[g])))
      sd_left <- sigma * sqrt(frac_left)
      hs <- rnorm(nsims, games$home_proj_live[g], sd_left)
      as <- rnorm(nsims, games$away_proj_live[g], sd_left)
      home_wins_draw <- runif(nsims) < games$home_win_prob[g]
      ### Swap scores where they disagree with the drawn winner (only affects points for tiebreaks)
      flip <- (hs > as) != home_wins_draw
      swap <- hs[flip]
      hs[flip] <- as[flip]
      as[flip] <- swap
    } else {
      hs <- rnorm(nsims, mu_sim[, h], sigma)
      as <- rnorm(nsims, mu_sim[, a], sigma)
    }
    h_win <- (hs > as) + 0.5 * (hs == as)
    wins[, h] <- wins[, h] + h_win
    wins[, a] <- wins[, a] + 1 - h_win
    pts[, h] <- pts[, h] + hs
    pts[, a] <- pts[, a] + as
    if(games$matchup_id[g] == as_of + 1) {
      win_next[, h] <- h_win
      win_next[, a] <- 1 - h_win
    }
  }

  ### Seeds: record, then points for
  key <- wins * 1e5 + pts
  ord <- t(apply(key, 1, order, decreasing = T))

  play_game <- function(x, y) {
    xs <- rnorm(nsims, mu_sim[cbind(1:nsims, x)], sigma)
    ys <- rnorm(nsims, mu_sim[cbind(1:nsims, y)], sigma)
    ifelse(xs > ys, x, y)
  }

  semi_1 <- play_game(ord[, 1], ord[, 4])
  semi_2 <- play_game(ord[, 2], ord[, 3])
  champ <- play_game(semi_1, semi_2)

  playoffs <- matrix(0, nsims, nt)
  for(s in 1:config$n_playoff_teams) {
    playoffs[cbind(1:nsims, ord[, s])] <- 1
  }
  last_place <- matrix(0, nsims, nt)
  last_place[cbind(1:nsims, ord[, nt])] <- 1
  champion <- matrix(0, nsims, nt)
  champion[cbind(1:nsims, champ)] <- 1

  list('ids' = ids,
       'wins' = wins,
       'pts' = pts,
       'playoffs' = playoffs,
       'last_place' = last_place,
       'champion' = champion,
       'win_next' = win_next)
}

summarise_sims <- function(sim, teams) {
  tibble('team_id' = sim$ids,
         'mean_wins' = colMeans(sim$wins),
         'mean_pts' = colMeans(sim$pts),
         'playoffs' = colMeans(sim$playoffs),
         'last_place' = colMeans(sim$last_place),
         'champ' = colMeans(sim$champion)) %>%
    left_join(select(teams, team_id, team), by = 'team_id') %>%
    select(team_id, team, everything())
}

### Effect of winning the next matchup on playoff and last place odds
get_leverage <- function(sim, teams) {
  map_dfr(seq_along(sim$ids), ~{
    w <- sim$win_next[, .x] == 1
    l <- sim$win_next[, .x] == 0
    tibble('team_id' = sim$ids[.x],
           'win_prob' = mean(w),
           'n_W' = sum(w),
           'n_L' = sum(l),
           'playoffs_W' = mean(sim$playoffs[w, .x]),
           'playoffs_L' = mean(sim$playoffs[l, .x]),
           'playoffs_baseline' = mean(sim$playoffs[, .x]),
           'ferry_W' = mean(sim$last_place[w, .x]),
           'ferry_L' = mean(sim$last_place[l, .x]),
           'ferry_baseline' = mean(sim$last_place[, .x]))
  }) %>%
    mutate('playoff_leverage' = playoffs_W - playoffs_L,
           'last_place_leverage' = ferry_W - ferry_L) %>%
    left_join(select(teams, team_id, team), by = 'team_id') %>%
    select(team_id, team, everything())
}

### Odds before any games have been played
uniform_odds <- function(teams) {
  mutate(select(teams, team_id, team),
         'mean_wins' = NA_real_,
         'mean_pts' = NA_real_,
         'playoffs' = config$n_playoff_teams/config$n_teams,
         'last_place' = 1/config$n_teams,
         'champ' = 1/config$n_teams)
}
