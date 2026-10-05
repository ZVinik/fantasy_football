### Gut-check driver: build win probabilities for the canonical example
### matchup (2026 matchup_id 12, game_id 69 -- Zach "All that is Wright"
### (team 4) vs Luke "Blasphemous Hot Takes" (team 12), the same pairing
### earlier Stage 2 validation used) and plot WP(t) over the whole week.
suppressMessages(library(tidyverse))
library(here)
library(glue)

season <- 2026
args <- commandArgs(trailingOnly = TRUE)
season <- if (length(args) >= 1) as.integer(args[1]) else season

## reuse win_prob.R's setup (everything up to the driver block) by sourcing
## just that portion -- avoids duplicating the whole engine here.
src <- readLines(here('real_time_probability/4_win_prob/win_prob.R'))
commandArgs <- function(trailingOnly = TRUE) as.character(season)
cut_idx <- grep('^pairings <-', src)
eval(parse(text = src[1:(cut_idx - 1)]), envir = globalenv())

wp <- build_matchup_wp(12, 69)
write_csv(wp, here('real_time_probability/data/win_prob_matchup12_check.csv'))
message(glue('Built {nrow(wp)} events for matchup 12 (team_a={wp$team_a[1]}, team_b={wp$team_b[1]})'))

team_names <- c('4' = 'Zach (All That is Wright)', '12' = 'Luke (Blasphemous Hot Takes)')
plot_df <- wp %>%
  mutate('team_a_name' = team_names[as.character(team_a)], 'team_b_name' = team_names[as.character(team_b)])

p <- ggplot(plot_df, aes(x = end_time, y = wp_after)) +
  geom_line(color = 'steelblue', linewidth = 0.4) +
  geom_hline(yintercept = 0.5, linetype = 'dashed', color = 'gray50') +
  scale_y_continuous(limits = c(0, 1), labels = scales::percent) +
  labs(title = glue('Win probability over time: {plot_df$team_a_name[1]} vs {plot_df$team_b_name[1]}'),
       subtitle = 'y-axis = P(team_a wins) = P(Zach wins)',
       x = 'Time', y = 'Win probability') +
  theme_minimal()

ggsave(here('real_time_probability/data/win_prob_matchup12_check.png'), p, width = 12, height = 6, dpi = 150)
message('Saved plot to data/win_prob_matchup12_check.png')

cat('\nFirst 5 rows:\n')
print(as.data.frame(head(wp %>% select(end_time, event, team_id, wp_after, mu_remaining_a, mu_remaining_b), 5)))
cat('\nLast 5 rows:\n')
print(as.data.frame(tail(wp %>% select(end_time, event, team_id, wp_after, mu_remaining_a, mu_remaining_b), 5)))
cat('\nWP summary:\n')
print(summary(wp$wp_after))
