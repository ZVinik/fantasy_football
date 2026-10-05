### Stage 4: start-cap handling (see the win-probability plan's "3a" section
### for the full design rationale). Two deterministic pieces, kept separate
### on purpose so the SP block never becomes a distributional coupling across
### a team's pitchers (which would break the analytic CLT win-probability
### path used everywhere else in the engine):
###
### 1. PROJECTION -- assume every team finishes the week with exactly its
###    matchup start_cap in starts. Never project a crossing; projected
###    remaining starts = cap - starts_used_so_far, each a FULL expected
###    start. This keeps future starts a set of independent full-start draws.
###
### 2. REALIZED CROSSING -- reactive, play-by-play. The pro-rated averaging
###    only ever applies to a start that ACTUALLY happens over the cap. The
###    instant an over-cap start (the (cap+1)th on some day, then (cap+2)th,
###    ...) begins in the live feed, that day's starts each count at
###    fraction = (cap - starts_before_that_day) / starts_begun_that_day.
###    Example from the plan: cap 8, two starts push the team from 7 to 9 on
###    one day -> (8-7)/2 = 0.5, BOTH of that day's starts count at half. A
###    third start that same day -> (8-7)/3 = 1/3 each. This retroactively
###    scales down the already-counted crossing-day starts AND values the
###    newest in-progress over-cap start at the same fraction; the fraction
###    uses starts BEGUN SO FAR today, so it updates live as each further
###    start begins and self-corrects to the final day-count fraction by the
###    day's end. Mirrors build_training_set.R:68 / Stage 2's realized-total
###    logic, but computed live from the running start count rather than
###    baked in post-hoc.
###
### Both are pure functions of counts (no state stored here) -- win_prob.R
### owns tracking `starts_used_so_far` and `starts_begun_today` per team as
### it walks a matchup's timeline.
###
### Verified directly against a real boundary day in data/red_flags/
### penalties.csv: Blasphemous Hot Takes, matchup 11 (2026), scoring_period
### 82 (cap=8, 5 starts used through the prior day, 4 more begin that day --
### Logan Webb 28.5, Bryce Elder -9, Kyle Harrison 22.5, Spencer Arrighetti
### 8.5, raw total 50.5). crossing_fraction(8, 5, 4) = (8-5)/4 = 0.75; scaled
### total = 50.5*0.75 = 37.875; implied penalty = 50.5-37.875 = 12.625 --
### essentially exact against the manually-curated ledger's 12.5 (the tiny
### residual is almost certainly the league's own half-point rounding).

#' Projected remaining starts for a team, given its matchup start_cap and how
#' many starts it's already used. Never negative (a team at or past cap
#' projects zero further start-driven points).
projected_remaining_starts <- function(cap, starts_used_so_far) {
  pmax(0, cap - starts_used_so_far)
}

#' The fraction TODAY's starts should each count for.
#' @param cap matchup start_cap
#' @param starts_before_today cumulative REAL starts (mlb_gs==1 or a bulk-guy
#'   relief_start per Stage 2's `outs >= 12` definition) through the END of
#'   the prior day -- i.e. NOT counting anything that began today.
#' @param starts_begun_today how many starts have begun TODAY so far,
#'   INCLUDING the one whose fraction is being asked about. Meant to be
#'   called live as each new start begins that day, so this grows by 1 each
#'   time and the fraction updates accordingly.
#' @return 1 if today's starts are still fully under the cap (no crossing
#'   yet), 0 if the team was already AT or OVER cap before today began (every
#'   start today is a full denial, matching Stage 2's cap-denied-start
#'   zeroing), or the pro-rated fraction on the exact day the cap is crossed.
crossing_fraction <- function(cap, starts_before_today, starts_begun_today) {
  if (starts_before_today >= cap) return(0)
  if (starts_before_today + starts_begun_today <= cap) return(1)
  (cap - starts_before_today) / starts_begun_today
}

## --- smoke test -------------------------------------------------------------
if (sys.nframe() == 0) {
  cat('example: cap=8, 7 starts used before today, 2 starts begin today (7->9):\n')
  cat('  1st start today, fraction =', crossing_fraction(8, 7, 1),
      '(still under cap after just this one -- 7+1=8<=8)\n')
  cat('  2nd start today, fraction =', crossing_fraction(8, 7, 2),
      '(crossed: (8-7)/2 = 0.5, BOTH of todays starts retroactively count at half)\n\n')

  cat('example: same day, a 3rd start also begins (7->10):\n')
  cat('  3rd start today, fraction =', round(crossing_fraction(8, 7, 3), 3),
      '((8-7)/3 = 0.333, all three now count at a third each)\n\n')

  cat('example: team already at cap (8 used) before today -- every start today denied:\n')
  cat('  fraction =', crossing_fraction(8, 8, 1), '(0, matches Stage 2 cap-denied-start zeroing)\n\n')

  cat('example: team well under cap (3 used before today, 1 start today):\n')
  cat('  fraction =', crossing_fraction(8, 3, 1), '(1, no crossing at all)\n\n')

  cat('example: projected remaining starts, team at 5/8 used:\n')
  cat('  projected_remaining_starts(8, 5) =', projected_remaining_starts(8, 5), '\n')
  cat('example: team already past cap (9 used against an 8 cap):\n')
  cat('  projected_remaining_starts(8, 9) =', projected_remaining_starts(8, 9), '(0, not negative)\n')
}
