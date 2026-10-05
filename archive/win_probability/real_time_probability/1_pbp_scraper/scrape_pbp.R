### Stage 1: scrape MLB play-by-play into moment-grouped fantasy stat events.
###
### A "moment" is the unit a win-probability change is modelled on: one at-bat
### result, or one mid-AB action (steal / wild pitch / balk / pickoff), each with
### its own timestamp. One moment can touch several players, so stats are stored
### long. Outputs per season:
###   data/pbp_events_<season>.csv   one row per (moment x player x stat)
###   data/pbp_moments_<season>.csv  one row per moment (viz / WP grain)
###   data/pbp_recon_<season>.csv    per-game stat-count check vs official box score
###
### Every game is reconciled against its box score. The box score is ground truth
### for points, so no game is ever dropped: any residual where the parsed totals
### diverge from the box score is written as a "reconcile" patch moment that trues
### each player's per-stat total up to the official line. This guarantees matchup
### point totals always tie out, while the bulk of the detail stays attributed to
### real moments. Patches are logged so structural divergences can be investigated.
###
### Parsing notes (learned from reconciliation against box scores):
###  - SB/CS are counted from runner movements (a double steal is two movements
###    but only one action event), and attached to the action moment when present.
###  - Caught stealing / pickoff can be a standalone play OR a mid-AB action.
###  - Errors use any credit code containing "error" (fielding, throwing, dropped).
###  - Pitcher outs come from count.outs deltas per play, which capture every out
###    type (incl. CS/pickoff outs) regardless of how the event is encoded.

library(tidyverse)
library(jsonlite)
library(httr)
library(here)
library(glue)

out_dir <- here('real_time_probability/data')

### --- stat maps -------------------------------------------------------------
bat_event_stat <- c('single' = 'h_1b', 'double' = 'h_2b', 'triple' = 'h_3b',
                    'home_run' = 'hr', 'walk' = 'bb', 'intent_walk' = 'bb',
                    'hit_by_pitch' = 'hbp', 'strikeout' = 'k',
                    'strikeout_double_play' = 'k',
                    'grounded_into_double_play' = 'gidp',
                    'grounded_into_triple_play' = 'gidp',
                    'sac_fly' = 'sf', 'sac_fly_double_play' = 'sf',
                    'sac_bunt' = 'sac_bunt', 'sac_bunt_double_play' = 'sac_bunt')
pit_hit_events <- c('single', 'double', 'triple', 'home_run')
action_set <- c('stolen_base_2b', 'stolen_base_3b', 'stolen_base_home',
                'caught_stealing_2b', 'caught_stealing_3b', 'caught_stealing_home',
                'pickoff_1b', 'pickoff_2b', 'pickoff_3b',
                'pickoff_caught_stealing_2b', 'pickoff_caught_stealing_3b',
                'pickoff_caught_stealing_home', 'wild_pitch', 'balk')
base_run_re <- 'stolen_base|caught_stealing|pickoff'

### role each stat is attributed under (used to label box-score reconcile patches)
stat_role <- c('h_1b' = 'bat', 'h_2b' = 'bat', 'h_3b' = 'bat', 'hr' = 'bat',
               'bb' = 'bat', 'ibb' = 'bat', 'hbp' = 'bat', 'sf' = 'bat',
               'sac_bunt' = 'bat', 'rbi' = 'bat', 'k' = 'bat', 'gidp' = 'bat',
               'err' = 'bat', 'of_assist' = 'bat', 'run' = 'run', 'sb' = 'run',
               'cs' = 'run', 'outs' = 'pit', 'hits_allowed' = 'pit', 'er' = 'pit',
               'bb_allowed' = 'pit', 'k_pit' = 'pit', 'hbp_allowed' = 'pit',
               'wp' = 'pit', 'balk' = 'pit', 'pickoff' = 'pit', 'run_allowed' = 'pit')

### --- robust JSON fetch -----------------------------------------------------
robust_fetch <- function(url, simplify = TRUE) {
  for (i in 1:50) {
    j <- try(fromJSON(content(GET(url), as = 'text', encoding = 'UTF-8'),
                      simplifyVector = simplify, flatten = simplify),
             silent = TRUE)
    if (!inherits(j, 'try-error')) return(j)
    Sys.sleep(0.5)
  }
  stop('fetch failed: ', url)
}

### --- final regular-season game ids on a date ------------------------------
pbp_game_ids <- function(date, game_type = 'R') {
  url <- glue('http://statsapi.mlb.com/api/v1/schedule/games/',
              '?sportId=1&gameType={game_type}&date={date}')
  sched <- robust_fetch(url)
  games <- sched$dates$games
  if (length(games) == 0) return(integer(0))
  games[[1]] %>%
    as_tibble() %>%
    filter(status.statusCode %in% c('F', 'FR')) %>%
    pull(gamePk)
}

### --- parse one game's feed into events + moments ---------------------------
scrape_pbp_game <- function(game_id) {
  feed <- robust_fetch(glue('https://statsapi.mlb.com/api/v1.1/game/{game_id}/feed/live'),
                       simplify = FALSE)
  plays <- feed$liveData$plays$allPlays
  if (length(plays) == 0) return(NULL)

  stat_rows <- list()
  meta_rows <- list()
  as_int <- function(x) if (is.null(x) || length(x) == 0) NA_integer_ else as.integer(x)
  add <- function(muid, time, mlbam_id, role, stat, n = 1) {
    if (is.na(muid)) return(invisible())
    stat_rows[[length(stat_rows) + 1]] <<-
      tibble('game_id' = game_id, 'moment_uid' = muid, 'end_time' = time,
             'mlbam_id' = as.integer(mlbam_id), 'role' = role, 'stat' = stat, 'n' = n)
  }
  ## state snapshot as of the END of each moment -- baserunners, score, and
  ## each active pitcher's running pitch count, all needed by Stage 3's
  ## in-progress pitcher EV model but not by Stage 1/2's point-scoring logic,
  ## so these are plain extra columns on `moments`, never `events` rows (they
  ## aren't additive stat counts and have no box-score counterpart to
  ## reconcile against).
  meta <- function(muid, time, inning, half, batter, pitcher, kind, event, desc,
                    on_1b = NA_integer_, on_2b = NA_integer_, on_3b = NA_integer_,
                    home_score = NA_integer_, away_score = NA_integer_,
                    pitch_count = NA_integer_) {
    meta_rows[[length(meta_rows) + 1]] <<-
      tibble('game_id' = game_id, 'moment_uid' = muid, 'end_time' = time,
             'inning' = as_int(inning), 'half' = half, 'batter_id' = as_int(batter),
             'pitcher_id' = as_int(pitcher), 'kind' = kind, 'event' = event,
             'description' = desc, 'on_1b' = as_int(on_1b), 'on_2b' = as_int(on_2b),
             'on_3b' = as_int(on_3b), 'home_score' = as_int(home_score),
             'away_score' = as_int(away_score), 'pitch_count' = as_int(pitch_count))
  }

  prev_half <- ''
  prev_outs <- 0L
  pitch_count_by_pitcher <- c()   # running in-game pitch count, keyed by pitcher id

  for (p in plays) {
    seen_br <- character(0)   # per-play runner dedup (a play can list a runner twice)
    et <- p$result$eventType %||% ''
    abi <- p$about$atBatIndex %||% NA_integer_
    time <- p$about$endTime %||% NA_character_
    inning <- p$about$inning
    half <- p$about$halfInning %||% NA_character_
    bat <- p$matchup$batter$id
    pit <- p$matchup$pitcher$id

    ## ---- state as of the end of this play: score + baserunners --------------
    ## matchup.postOnFirst/Second/Third is NULL when the base is empty and an
    ## object with $id when occupied -- this is the state AFTER the play
    ## resolves, i.e. exactly the "moment ends, what does the diamond look
    ## like" snapshot every moment in this play should carry.
    on_1b <- p$matchup$postOnFirst$id %||% NA_integer_
    on_2b <- p$matchup$postOnSecond$id %||% NA_integer_
    on_3b <- p$matchup$postOnThird$id %||% NA_integer_
    home_score <- p$result$homeScore %||% NA_integer_
    away_score <- p$result$awayScore %||% NA_integer_

    ## ---- running in-game pitch count for the active pitcher ------------------
    ## playEvents[].pitchNumber resets to 1 each new at-bat (it's "pitch N of
    ## THIS at-bat", not cumulative), so the pitcher's cumulative in-game pitch
    ## count has to be accumulated here by counting each isPitch==TRUE event as
    ## it's seen, keyed by pitcher id (covers a mid-inning pitching change).
    n_pitches_this_play <- sum(map_lgl(p$playEvents, ~ isTRUE(.x$isPitch)))
    ## indexing an unset name on a plain numeric vector returns NA (not NULL),
    ## so %||% doesn't catch a first-time pitcher -- must check is.na() explicitly.
    ## pit itself can be NULL (matchup.pitcher missing on a rare play), which
    ## would make as.character(pit) length-0 and break the vector index/assign.
    pit_key <- as.character(pit) %||% NA_character_
    prev_count <- pitch_count_by_pitcher[pit_key]
    prev_count <- if (length(prev_count) == 0 || is.na(prev_count)) 0L else prev_count
    pitch_count_by_pitcher[pit_key] <- prev_count + n_pitches_this_play
    pitch_count <- unname(pitch_count_by_pitcher[pit_key])

    ## ---- action moments (steal / cs / pickoff / wp / balk) ----
    actions <- list()
    for (e in p$playEvents) {
      if ((e$type %||% '') != 'action') next
      aet <- e$details$eventType %||% ''
      if (!aet %in% action_set) next
      muid <- glue("{game_id}-{sprintf('%03d', abi)}-a{sprintf('%02d', e$index %||% 0)}")
      atime <- e$endTime %||% time
      meta(muid, atime, inning, half, e$player$id, pit, 'action',
           e$details$event %||% '', e$details$description %||% '',
           on_1b, on_2b, on_3b, home_score, away_score, pitch_count)
      actions[[length(actions) + 1]] <-
        list('muid' = muid, 'time' = atime, 'aet' = aet, 'runner' = as_int(e$player$id))
    }
    find_act <- function(runner_id, rev_et) {
      if (length(actions) == 0) return(NULL)
      exact <- keep(actions, ~ .x$aet == rev_et && isTRUE(.x$runner == runner_id))
      if (length(exact) > 0) return(exact[[1]])
      fam <- str_extract(rev_et, base_run_re)
      if (!is.na(fam)) {
        f <- keep(actions, ~ str_detect(.x$aet, fam))
        if (length(f) > 0) return(f[[1]])
      }
      NULL
    }

    ## ---- at-bat result moment ----
    ab_muid <- NA_character_
    if (et != '') {
      ab_muid <- glue("{game_id}-{sprintf('%03d', abi)}-r")
      meta(ab_muid, time, inning, half, bat, pit, 'at_bat',
           p$result$event %||% '', p$result$description %||% '',
           on_1b, on_2b, on_3b, home_score, away_score, pitch_count)
    }
    ## fallback target for runs/errors when an at-bat didn't complete the play
    last_act_muid <- if (length(actions) > 0) actions[[length(actions)]]$muid else NA_character_
    last_act_time <- if (length(actions) > 0) actions[[length(actions)]]$time else time
    base_muid <- if (!is.na(ab_muid)) ab_muid else last_act_muid
    base_time <- if (!is.na(ab_muid)) time else last_act_time

    ## ---- batter outcome + pitcher hit/bb/k/hbp ----
    if (et %in% names(bat_event_stat)) {
      add(ab_muid, time, bat, 'bat', bat_event_stat[[et]])
      if (et == 'intent_walk') add(ab_muid, time, bat, 'bat', 'ibb')
    }
    if (et %in% pit_hit_events) add(ab_muid, time, pit, 'pit', 'hits_allowed')
    ## official bb_allowed = baseOnBalls + intentionalWalks, and baseOnBalls already
    ## includes intentional ones, so an IBB must add 2 (matches batting side's bb+ibb)
    if (et == 'walk') add(ab_muid, time, pit, 'pit', 'bb_allowed')
    if (et == 'intent_walk') add(ab_muid, time, pit, 'pit', 'bb_allowed', 2)
    if (et %in% c('strikeout', 'strikeout_double_play')) add(ab_muid, time, pit, 'pit', 'k_pit')
    if (et == 'hit_by_pitch') add(ab_muid, time, pit, 'pit', 'hbp_allowed')
    rbi <- p$result$rbi %||% 0
    if (rbi > 0) add(ab_muid, time, bat, 'bat', 'rbi', rbi)

    ## ---- wild pitch / balk action events ----
    wp_n <- 0L
    balk_n <- 0L
    for (a in actions) {
      if (a$aet == 'wild_pitch') { add(a$muid, a$time, pit, 'pit', 'wp'); wp_n <- wp_n + 1L }
      if (a$aet == 'balk')       { add(a$muid, a$time, pit, 'pit', 'balk'); balk_n <- balk_n + 1L }
    }

    ## ---- runner movements: runs, ER, errors, SB/CS/pickoff ----
    for (r in p$runners) {
      rev_et <- r$details$eventType %||% ''
      rid <- r$details$runner$id
      if ((r$movement$end %||% '') == 'score') {
        add(base_muid, base_time, rid, 'run', 'run')
        rp <- r$details$responsiblePitcher$id %||% pit
        ## run_allowed = earned + unearned runs charged to the pitcher of record
        ## for this run. Not a scoring stat (scoring_rules.csv has no weight
        ## for it, so Stage 2's join simply ignores it) -- it exists purely so
        ## Stage 3 can track a pitcher's live score/state without having to
        ## re-derive "earned or not" itself; `er` (the existing fantasy stat)
        ## is unaffected and still only fires on earned runs.
        add(base_muid, base_time, rp, 'pit', 'run_allowed')
        if (isTRUE(r$details$earned)) add(base_muid, base_time, rp, 'pit', 'er')
      }
      for (cr in (r$credits %||% list())) {
        code <- cr$credit %||% ''
        ## Layer 1 records what the official box score records, including catcher's
        ## interference, which MLB charges as a fielding error to the catcher. The
        ## CI moment is tagged (event = "Catcher Interference") so Layer 2 can
        ## reverse the penalty (league rule: no fielder penalized) and instead
        ## credit the hitter a walk.
        if (str_detect(code, 'error') || code == 'c_catcher_interf') {
          add(base_muid, base_time, cr$player$id, 'bat', 'err')
        }
        ## outfield assist: unambiguous dedicated credit code, no infield/outfield
        ## guesswork needed (unlike the raw box-score assists total, which mixes
        ## both and can't be split reliably if a player moved positions mid-game)
        if (code == 'f_assist_of') {
          add(base_muid, base_time, cr$player$id, 'bat', 'of_assist')
        }
      }
      if (str_detect(rev_et, base_run_re)) {
        a <- find_act(rid, rev_et)
        tmuid <- if (!is.null(a)) a$muid else base_muid
        ttime <- if (!is.null(a)) a$time else base_time
        ## key includes the base (via rev_et, e.g. stolen_base_2b vs _3b) so a true
        ## double steal by one runner in one play (2nd then 3rd) counts twice, while
        ## a genuine duplicate row for the same base is still deduped
        sb_key <- paste(rid, rev_et)
        cs_key <- paste(rid, rev_et)
        ## MLB's feed sometimes tags every runner's movement row in a play with the
        ## play's dominant eventType (e.g. "caught_stealing_3b") even for a runner
        ## who safely advanced on that same play -- isOut is the source of truth for
        ## whether *this* runner was actually put out
        is_out <- isTRUE(r$movement$isOut)
        if (str_detect(rev_et, 'stolen_base') && !sb_key %in% seen_br) {
          add(tmuid, ttime, rid, 'run', 'sb'); seen_br <- c(seen_br, sb_key)
        }
        if (str_detect(rev_et, 'caught_stealing') && is_out && !cs_key %in% seen_br) {
          add(tmuid, ttime, rid, 'run', 'cs'); seen_br <- c(seen_br, cs_key)
        }
        ## official pitching.pickoffs counts both a clean pickoff (pickoff_1b/2b/3b)
        ## and a pickoff-caught-stealing (the runner is out via a pickoff move that
        ## turns into a CS run-down); pickoff_error is an error, not a pickoff
        if (str_detect(rev_et, '^pickoff_[123]b$') ||
              (str_detect(rev_et, '^pickoff_caught_stealing') && is_out))
          add(tmuid, ttime, pit, 'pit', 'pickoff')
      }
      ## a wild pitch that merely advances a runner an extra base on a play whose
      ## headline event is something else (e.g. a steal) sometimes appears ONLY as a
      ## runner movement row, with no action playEvent of its own. Most wild pitches
      ## already have a real action (caught by the actions-loop above into wp_n) --
      ## only add one here if there is no matching wild_pitch action in this play,
      ## so a WP with a proper action is never double-counted.
      if (rev_et == 'wild_pitch' && !any(map_lgl(actions, ~.x$aet == 'wild_pitch'))) {
        wp_key <- paste(abi, 'wp_runner_move')
        if (!wp_key %in% seen_br) {
          add(base_muid, base_time, pit, 'pit', 'wp'); seen_br <- c(seen_br, wp_key)
          wp_n <- wp_n + 1L
        }
      }
    }

    ## ---- standalone-play fallback for wild pitch / balk ----
    if (et == 'wild_pitch' && wp_n == 0) add(ab_muid, time, pit, 'pit', 'wp')
    if (et == 'balk' && balk_n == 0) add(ab_muid, time, pit, 'pit', 'balk')

    ## ---- pitcher outs via count.outs delta (captures every out type) ----
    half_id <- paste(inning, half)
    outs_after <- p$count$outs %||% prev_outs
    outs_before <- if (half_id != prev_half) 0L else prev_outs
    d <- outs_after - outs_before
    out_muid <- if (!is.na(ab_muid)) ab_muid else last_act_muid
    out_time <- if (!is.na(ab_muid)) time else last_act_time
    if (d > 0) add(out_muid, out_time, pit, 'pit', 'outs', d)
    prev_half <- half_id
    prev_outs <- outs_after
  }

  events <- bind_rows(stat_rows)
  moments <- bind_rows(meta_rows) %>% distinct(moment_uid, .keep_all = TRUE)

  order_tbl <-
    moments %>%
    arrange(end_time, moment_uid) %>%
    mutate('moment_id' = row_number()) %>%
    select(moment_uid, moment_id)

  ## MLB's own game-date (not derivable by truncating end_time's UTC timestamp --
  ## a night game easily starts before local midnight but after UTC midnight, so
  ## naive UTC-to-date casting puts some or all of a game's plays on the wrong
  ## calendar day). This is what the fantasy roster/lineup join must key on.
  game_date <- feed$gameData$datetime$officialDate %||% NA_character_
  events <- events %>% left_join(order_tbl, by = 'moment_uid') %>%
    mutate('game_date' = game_date)
  moments <- moments %>% left_join(order_tbl, by = 'moment_uid') %>%
    mutate('game_date' = game_date) %>%
    arrange(moment_id)

  list('events' = events, 'moments' = moments)
}

### --- fetch one game's official box score (shared by reconcile + pitcher meta)
fetch_box <- function(game_id) {
  robust_fetch(glue('http://statsapi.mlb.com/api/v1/game/{game_id}/boxscore'),
               simplify = FALSE)
}

### --- reconcile one game's stat counts vs the official box score ------------
reconcile_pbp <- function(game_id, events, box) {
  box_player <- function(side) {
    pl <- box$teams[[side]]$players
    map_dfr(names(pl), function(k) {
      d <- pl[[k]]; b <- d$stats$batting; f <- d$stats$fielding; pt <- d$stats$pitching
      tibble('mlbam_id' = d$person$id,
        'h_1b' = (b$hits %||% 0) - (b$doubles %||% 0) - (b$triples %||% 0) - (b$homeRuns %||% 0),
        'h_2b' = b$doubles %||% 0, 'h_3b' = b$triples %||% 0, 'hr' = b$homeRuns %||% 0,
        'bb' = b$baseOnBalls %||% 0, 'ibb' = b$intentionalWalks %||% 0,
        'hbp' = b$hitByPitch %||% 0, 'sf' = b$sacFlies %||% 0,
        'sac_bunt' = b$sacBunts %||% 0, 'run' = b$runs %||% 0,
        'rbi' = b$rbi %||% 0, 'k' = b$strikeOuts %||% 0,
        'gidp' = (b$groundIntoDoublePlay %||% 0) + (b$groundIntoTriplePlay %||% 0),
        'sb' = b$stolenBases %||% 0, 'cs' = b$caughtStealing %||% 0, 'err' = f$errors %||% 0,
        'outs' = pt$outs %||% 0, 'hits_allowed' = pt$hits %||% 0, 'er' = pt$earnedRuns %||% 0,
        'run_allowed' = pt$runs %||% 0,
        'bb_allowed' = (pt$baseOnBalls %||% 0) + (pt$intentionalWalks %||% 0),
        'k_pit' = pt$strikeOuts %||% 0, 'hbp_allowed' = pt$hitByPitch %||% 0,
        'wp' = pt$wildPitches %||% 0, 'balk' = pt$balks %||% 0, 'pickoff' = pt$pickoffs %||% 0)
    })
  }
  box_tot <-
    bind_rows(box_player('home'), box_player('away')) %>%
    pivot_longer(-mlbam_id, names_to = 'stat', values_to = 'official') %>%
    filter(official != 0)
  ## of_assist has no clean official counterpart -- the box score's fielding
  ## assists total mixes infield and outfield, so it can't be reconciled against;
  ## this stat is a Layer-1 addition beyond what the box score cleanly exposes
  my_tot <-
    events %>%
    filter(stat != 'of_assist') %>%
    group_by(mlbam_id, stat) %>%
    summarise('mine' = sum(n), .groups = 'drop')

  full_join(my_tot, box_tot, by = c('mlbam_id', 'stat')) %>%
    mutate('mine' = replace_na(mine, 0), 'official' = replace_na(official, 0),
           'diff' = mine - official, 'game_id' = game_id) %>%
    filter(diff != 0)
}

### --- build a box-score reconcile patch from a game's mismatches ------------
### Returns events + a single synthetic moment that trues each player's per-stat
### total up to the official box score (patch n = official - mine = -diff). The
### moment sorts last in the game so it never displaces real moment ordering.
build_patch <- function(game_id, mism, moments) {
  if (nrow(mism) == 0) return(NULL)
  patch_uid <- glue('{game_id}-recon')
  last_time <- if (nrow(moments) > 0) max(moments$end_time, na.rm = TRUE) else NA_character_
  next_id <- if (nrow(moments) > 0) max(moments$moment_id, na.rm = TRUE) + 1L else 1L
  game_date <- if (nrow(moments) > 0) moments$game_date[1] else NA_character_

  patch_events <-
    mism %>%
    transmute('game_id' = game_id, 'moment_uid' = patch_uid, 'end_time' = last_time,
              'mlbam_id' = mlbam_id, 'role' = unname(stat_role[stat]),
              'stat' = stat, 'n' = -diff, 'moment_id' = next_id, 'game_date' = game_date) %>%
    filter(n != 0)

  patch_moment <-
    tibble('game_id' = game_id, 'moment_uid' = patch_uid, 'end_time' = last_time,
           'inning' = NA_integer_, 'half' = NA_character_, 'batter_id' = NA_integer_,
           'pitcher_id' = NA_integer_, 'kind' = 'reconcile',
           'event' = 'box_score_patch',
           'description' = glue('reconcile to official box score ',
                                '({nrow(patch_events)} stat cells)'),
           'moment_id' = next_id, 'game_date' = game_date)

  list('events' = patch_events, 'moment' = patch_moment)
}

### --- per-game pitcher role / line from the official box score -------------
### Captures only raw MLB signals. The league's notion of a "Game Started"
### (Bulk Guy / Opener) and the start- and relief-appearance caps depend on a
### team's starting LINEUP and roster moves, which Stage 1 doesn't have, so those
### judgments are left to the scoring stage. What we capture here is everything
### the three special pitcher rules and the QS/CG/SHO/no-no/perfect bonuses need:
### MLB games-started flag, complete-game/shutout flags, the full line, and a few
### relief signals (saves/holds/games-finished/inherited runners).
pitcher_meta <- function(game_id, box, game_date = NA_character_) {
  side_meta <- function(side) {
    pl <- box$teams[[side]]$players
    map_dfr(names(pl), function(k) {
      d <- pl[[k]]; pt <- d$stats$pitching
      bf <- pt$battersFaced %||% 0
      outs <- pt$outs %||% 0
      if (bf == 0 && outs == 0) return(NULL)   # didn't pitch
      tibble('game_id' = game_id, 'game_date' = game_date, 'mlbam_id' = d$person$id,
             'player' = d$person$fullName %||% NA_character_,
             'team' = box$teams[[side]]$team$abbreviation %||% side,
             'mlb_gs' = pt$gamesStarted %||% 0, 'batters_faced' = bf,
             'outs' = outs, 'ip' = outs / 3,
             'hits_allowed' = pt$hits %||% 0, 'runs' = pt$runs %||% 0,
             'er' = pt$earnedRuns %||% 0,
             'bb_allowed' = (pt$baseOnBalls %||% 0) + (pt$intentionalWalks %||% 0),
             'hbp_allowed' = pt$hitByPitch %||% 0, 'k_pit' = pt$strikeOuts %||% 0,
             'wp' = pt$wildPitches %||% 0, 'balk' = pt$balks %||% 0,
             'pickoff' = pt$pickoffs %||% 0, 'cg' = pt$completeGames %||% 0,
             'sho' = pt$shutouts %||% 0, 'win' = pt$wins %||% 0,
             'loss' = pt$losses %||% 0, 'save' = pt$saves %||% 0,
             'hold' = pt$holds %||% 0, 'blown_save' = pt$blownSaves %||% 0,
             'games_finished' = pt$gamesFinished %||% 0,
             'inherited_runners' = pt$inheritedRunners %||% 0)
    })
  }
  bind_rows(side_meta('home'), side_meta('away'))
}

### --- scrape + reconcile a set of dates, write season files -----------------
scrape_pbp <- function(season, dates, game_type = 'R', write = TRUE) {
  ## MLB's schedule endpoint can list the same gamePk under more than one date
  ## query (e.g. a postponed/resumed game straddling the makeup date), so dedupe
  ## by gamePk or the game gets scraped and its points double-counted.
  game_ids <- unique(unlist(map(dates, ~pbp_game_ids(.x, game_type))))
  message(glue('{length(game_ids)} games across {length(dates)} dates'))

  all_events <- list(); all_moments <- list(); all_recon <- list()
  all_pitchers <- list()
  minor <- c()       # patched, tiny edge (|diff| <= 1, few cells, e.g. rule-9.16)
  structural <- c()  # patched, but a larger divergence worth investigating
  failed <- list()   # games that could not be parsed (must never be silent)
  pb <- progress::progress_bar$new(
    format = '  scraping [:bar] :current/:total games (:percent) eta: :eta',
    total = length(game_ids), clear = FALSE, width = 80)
  for (gid in game_ids) {
    pb$tick()
    g <- tryCatch(scrape_pbp_game(gid),
                  error = function(e) structure(NULL, 'err' = conditionMessage(e)))
    if (is.null(g) || nrow(g$events) == 0) {
      failed[[as.character(gid)]] <- attr(g, 'err') %||% 'no events parsed'
      next
    }
    box <- fetch_box(gid)
    gdate <- if (nrow(g$moments) > 0) g$moments$game_date[1] else NA_character_
    all_pitchers[[length(all_pitchers) + 1]] <- pitcher_meta(gid, box, gdate)
    mism <- reconcile_pbp(gid, g$events, box)
    if (nrow(mism) > 0) {
      all_recon[[length(all_recon) + 1]] <- mism
      ## every game is kept and trued up to the box score; classify only for logs
      if (any(abs(mism$diff) > 1) || nrow(mism) > 3) structural <- c(structural, gid)
      else minor <- c(minor, gid)
      patch <- build_patch(gid, mism, g$moments)
      if (!is.null(patch)) {
        g$events <- bind_rows(g$events, patch$events)
        g$moments <- bind_rows(g$moments, patch$moment)
      }
    }
    all_events[[length(all_events) + 1]] <- g$events
    all_moments[[length(all_moments) + 1]] <- g$moments
  }

  events <- bind_rows(all_events) %>% mutate('season' = season)
  moments <- bind_rows(all_moments) %>% mutate('season' = season)
  pitchers <- bind_rows(all_pitchers) %>% mutate('season' = season)
  recon <- bind_rows(all_recon)

  n_ok <- length(game_ids) - length(failed)
  message(glue('reconciled {n_ok}/{length(game_ids)} games | all kept | ',
               '{length(minor)} minor-edge patched | ',
               '{length(structural)} structural patched | ',
               '{nrow(recon)} stat-cells trued to box score'))
  message(glue('captured {nrow(pitchers)} pitcher-game lines ',
               '({sum(pitchers$mlb_gs)} MLB starts, {sum(pitchers$cg)} CG)'))
  if (length(structural) > 0)
    message('  structural game_ids (patched, review attribution): ',
            paste(structural, collapse = ', '))
  if (length(failed) > 0) {
    ## a dropped game silently corrupts matchup totals -- never let it pass quietly
    warning(glue('{length(failed)} game(s) FAILED to parse and are missing from ',
                 'output; their points will not tie out. Investigate before use.'),
            call. = FALSE)
    for (gid in names(failed))
      message(glue('  FAILED {gid}: {failed[[gid]]}'))
  }

  if (write) {
    write_csv(events, file.path(out_dir, glue('pbp_events_{season}.csv')))
    write_csv(moments, file.path(out_dir, glue('pbp_moments_{season}.csv')))
    write_csv(pitchers, file.path(out_dir, glue('pbp_pitchers_{season}.csv')))
    write_csv(recon, file.path(out_dir, glue('pbp_recon_{season}.csv')))
  }

  invisible(list('events' = events, 'moments' = moments, 'pitchers' = pitchers,
                 'recon' = recon, 'structural' = structural, 'failed' = failed))
}
