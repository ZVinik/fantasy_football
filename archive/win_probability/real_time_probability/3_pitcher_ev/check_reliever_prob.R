### Quick lookup tool: input a live RELIEVER state (entry context + what's
### happened since), see P(save)/P(hold)/P(blown_save)/P(no_decision) and the
### bonus EV. Not a pipeline stage -- a manual gut-check CLI for
### pitcher_ev.R's fitted reliever outcome model.
###
### Run: Rscript real_time_probability/3_pitcher_ev/check_reliever_prob.R \
###        <entry_inning> <entry_margin> <entry_outs> <entry_base_state> \
###        <outs_since_entry> <runs_since_entry> <base_state>
### base_state (both entry and current): empty, 1, 2, 3, 1_2, 1_3, 2_3, 1_2_3
### Example: Rscript real_time_probability/3_pitcher_ev/check_reliever_prob.R 9 2 0 empty 0 0 empty
###          Rscript real_time_probability/3_pitcher_ev/check_reliever_prob.R 9 2 0 empty 1 2 empty
suppressMessages(source(here::here('real_time_probability/3_pitcher_ev/pitcher_ev.R')))

valid_base_states <- c('empty', '1', '2', '3', '1_2', '1_3', '2_3', '1_2_3')

args <- commandArgs(trailingOnly = TRUE)
if (length(args) < 7) {
  stop('Usage: Rscript check_reliever_prob.R <entry_inning> <entry_margin> <entry_outs> ',
       '<entry_base_state> <outs_since_entry> <runs_since_entry> <base_state>\n',
       'base_state: ', paste(valid_base_states, collapse = ', '), '\n',
       'Example: Rscript check_reliever_prob.R 9 2 0 empty 0 0 empty', call. = FALSE)
}

entry_inning <- as.integer(args[1])
entry_margin <- as.integer(args[2])
entry_outs <- as.integer(args[3])
entry_base_state <- args[4]
outs_since_entry <- as.integer(args[5])
runs_since_entry <- as.integer(args[6])
base_state <- args[7]

if (!entry_base_state %in% valid_base_states || !base_state %in% valid_base_states) {
  stop('base_state must be one of: ', paste(valid_base_states, collapse = ', '), call. = FALSE)
}

situation <- is_save_situation(entry_margin, entry_base_state)

cat(glue('entry: inning {entry_inning}, margin {entry_margin}, {entry_outs} outs, ',
         'base_state {entry_base_state}'), '\n')
cat(glue('since entry: {outs_since_entry} outs, {runs_since_entry} runs, ',
         'now base_state {base_state}'), '\n')
cat(glue('save situation (Rule 9.19(d) entry conditions)? {situation}'), '\n\n')

if (!situation) {
  cat('Not a save situation at entry -- bonus EV = 0 (gated out, no model lookup).\n')
} else {
  probs <- p_reliever_outcome(entry_inning, entry_margin, entry_outs, entry_base_state,
                               outs_since_entry, runs_since_entry, base_state)
  bonus_ev <- 3 * probs['save'] + 2 * probs['hold'] - 2 * probs['blown_save']

  cat(glue('  P(save)         = {sprintf("%.1f%%", 100 * probs["save"])}'), '\n')
  cat(glue('  P(hold)         = {sprintf("%.1f%%", 100 * probs["hold"])}'), '\n')
  cat(glue('  P(blown_save)   = {sprintf("%.1f%%", 100 * probs["blown_save"])}'), '\n')
  cat(glue('  P(no_decision)  = {sprintf("%.1f%%", 100 * probs["no_decision"])}'), '\n')
  cat(glue('  bonus EV        = {round(bonus_ev, 2)} points ',
           '(3*{round(probs["save"],3)} + 2*{round(probs["hold"],3)} - 2*{round(probs["blown_save"],3)})'),
      '\n')
}
