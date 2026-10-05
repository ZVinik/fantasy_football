### Quick lookup tool: input a live pitcher state, see P(QS), P(CG-bonus),
### and the EV those add on top of realized points. Not a pipeline stage --
### a manual gut-check CLI for pitcher_ev.R's fitted grid/model.
###
### Run: Rscript real_time_probability/3_pitcher_ev/check_qs_prob.R <outs> <er> <pitch_count> <base_state> [realized_points]
### base_state: empty, 1, 2, 3, 1_2, 1_3, 2_3, or 1_2_3 (which bases are occupied)
### Example: Rscript real_time_probability/3_pitcher_ev/check_qs_prob.R 15 2 92 empty
###          Rscript real_time_probability/3_pitcher_ev/check_qs_prob.R 18 3 100 1_2_3 12.5
suppressMessages(source(here::here('real_time_probability/3_pitcher_ev/pitcher_ev.R')))

valid_base_states <- c('empty', '1', '2', '3', '1_2', '1_3', '2_3', '1_2_3')

args <- commandArgs(trailingOnly = TRUE)
if (length(args) < 4) {
  stop('Usage: Rscript check_qs_prob.R <outs> <er> <pitch_count> <base_state> [realized_points]\n',
       'base_state: ', paste(valid_base_states, collapse = ', '), '\n',
       'Example: Rscript check_qs_prob.R 15 2 92 empty', call. = FALSE)
}

outs <- as.integer(args[1])
er <- as.integer(args[2])
pitch_count <- as.integer(args[3])
base_state <- args[4]
realized_points <- if (length(args) >= 5) as.numeric(args[5]) else NA_real_

if (!base_state %in% valid_base_states) {
  stop('base_state must be one of: ', paste(valid_base_states, collapse = ', '),
       ' -- got "', base_state, '"', call. = FALSE)
}

qs_prob <- p_qs(outs, er, pitch_count, base_state)
cg_prob <- p_cg_bonus(outs, er, pitch_count, base_state)
sho_prob <- p_sho(outs, er, pitch_count, base_state)
bonus_ev <- 5 * qs_prob + 5 * cg_prob + 5 * sho_prob

## glue() trims a single trailing newline from its own output by default, so
## a plain cat(glue('...\n')) silently loses that final \n -- appending '\n'
## OUTSIDE the glue() call (as a separate cat() argument) avoids relying on
## glue's own newline surviving the trim.
cat(glue('state: outs = {outs} ({round(outs/3, 1)} IP), er = {er}, pitch_count = {pitch_count}, ',
         'base_state = {base_state}'), '\n\n')
cat(glue('  P(quality start)  = {sprintf("%.1f%%", 100 * qs_prob)}'), '\n')
cat(glue('  P(CG bonus)       = {sprintf("%.2f%%", 100 * cg_prob)}'), '\n')
cat(glue('  P(shutout)        = {sprintf("%.2f%%", 100 * sho_prob)}'), '\n')
cat(glue('  bonus EV          = {round(bonus_ev, 2)} points ',
         '(5 * {round(qs_prob, 3)} + 5 * {round(cg_prob, 4)} + 5 * {round(sho_prob, 4)})'), '\n')

if (!is.na(realized_points)) {
  total <- realized_points + bonus_ev
  cat(glue('\n  realized points so far = {realized_points}'), '\n')
  cat(glue('  total expected points  = {round(total, 2)}'), '\n')
}

## rough support indicator: how many historical starter-moments sat at this
## exact (outs, er, base_state) in the training stream. The GAM interpolates
## smoothly regardless, so a low count here doesn't mean the estimate is
## unreliable -- it just flags how directly observed vs model-inferred it is.
stream <- read_csv(file.path(data_dir, 'starter_state_stream_2023_2025.csv'), show_col_types = FALSE)
n_hist <- stream %>%
  filter(outs == !!outs, er == !!er, base_state == !!base_state) %>%
  nrow()
cat(glue('\n  ({n_hist} historical starter-moments at this exact (outs, er, base_state); ',
         'GAM interpolates pitch_count and smooths across neighbors regardless)'), '\n')
