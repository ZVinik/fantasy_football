library(shiny)
library(gt)

wide_panel <- function(...) {
  mainPanel(width = 12, ...)
}

spin <- function(x) {
  shinycssloaders::withSpinner(x, color = '#1a2e4a')
}

shinyUI(navbarPage(tags$span(config$league_name, '\U0001F3C8'),
                   id = 'navbar',
                   theme = shinythemes::shinytheme('united'),
                   header = tags$style(HTML("
                     .navbar { background-color: #1a2e4a !important; border-color: #1a2e4a !important; }
                     .navbar .navbar-brand, .navbar .nav > li > a { color: #ffffff !important; }
                     .navbar .nav > li > a:hover, .navbar .nav > .active > a { background-color: #2c4a6e !important; color: #ffffff !important; }
                   ")),

                   tabPanel('Stats',
                            value = 'stats',
                            wide_panel(
                              spin(gt_output('standings_table')),
                              br(),
                              spin(gt_output('position_table')),
                              br(),
                              spin(gt_output('weekly_scores_table')),
                              br(),
                              spin(gt_output('whatif_table')),
                              br()
                            )
                   ),

                   tabPanel('Season Simulations',
                            value = 'sims',
                            wide_panel(
                              p(glue('Odds come from {format(config$nsims, big.mark = ",")} simulated seasons. Each team\'s scoring ',
                                     'blends its season average with ESPN\'s projection for its current roster; the projection ',
                                     'currently gets {proj_weight}% of the weight, shrinking as the season goes on.'),
                                style = 'font-size: 16px;'),
                              spin(gt_output('odds_table')),
                              br(),
                              fluidRow(column(3, selectInput('odds_metric', 'Odds over time',
                                                             choices = c('Playoff Odds' = 'playoffs',
                                                                         'Championship Odds' = 'champ',
                                                                         'Last Place Odds' = 'last_place')))),
                              spin(plotOutput('odds_plot', height = '600px')),
                              br(),
                              p('Matchup leverage: grey dot = current odds, red = odds if the team loses this week, green = odds if it wins. Teams are sorted by the swing (shown next to the name), and teams whose matchup is already decided are hidden. Hover for details.',
                                style = 'font-size: 16px;'),
                              spin(plotly::plotlyOutput('leverage_plot', height = '850px')),
                              br(),
                              spin(gt_output('win_dist_table')),
                              br()
                            )
                   ),

                   tabPanel('Weekly Summary',
                            value = 'weekly',
                            wide_panel(
                              fluidRow(column(3, selectInput('week', 'Week', choices = week_choices, selected = latest_week))),
                              spin(gt_output('scoreboard_table')),
                              br(),
                              spin(gt_output('week_standings_table')),
                              br(),
                              spin(gt_output('top_performers_table')),
                              br()
                            )
                   ),

                   tabPanel('MVPs',
                            value = 'mvps',
                            wide_panel(
                              fluidRow(column(3, selectInput('mvp_scope', 'All-Star Teams',
                                                             choices = c('Season' = 'season', setNames(weeks_avail, paste('Week', weeks_avail)))))),
                              spin(gt_output('all_stars_table')),
                              br(),
                              spin(gt_output('best_games_table')),
                              br(),
                              fluidRow(column(3, selectInput('mvp_pos', 'Position Leaders',
                                                             choices = c('QB', 'RB', 'WR', 'TE', 'K', 'D/ST')))),
                              spin(gt_output('position_leaders_table')),
                              br(),
                              spin(gt_output('efficiency_table')),
                              br()
                            )
                   ),

                   footer = div(p(glue('Data from ESPN league {config$league_id}. Last updated {data_updated}.'),
                                  style = 'text-align: center; color: #888; margin: 20px;'))
))
