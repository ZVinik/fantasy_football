library(shiny)
library(gt)

shinyServer(function(input, output, session) {

  ### Stats ---------------------------------------------------------------------------------------------
  output$standings_table <- render_gt(make_standings_table(exp_standings, historical_odds, as_of_max, season))
  output$position_table <- render_gt(make_position_table(team_points, teams, season))
  output$weekly_scores_table <- render_gt(make_weekly_scores_table(team_points, teams, season))
  output$whatif_table <- render_gt(make_whatif_table(team_points, teams, exp_standings, season))

  ### Season Simulations --------------------------------------------------------------------------------
  output$odds_table <- render_gt(make_odds_table(historical_odds, team_strength, exp_standings, teams, as_of_max, season))
  output$odds_plot <- renderPlot(make_odds_plot(historical_odds, teams, input$odds_metric))
  output$leverage_table <- render_gt(make_leverage_table(leverage, teams, as_of_max + 1, season))
  output$win_dist_table <- render_gt(make_win_dist_table(distributions, teams, season))

  ### Weekly Summary ------------------------------------------------------------------------------------
  week <- reactive(as.numeric(input$week))
  output$scoreboard_table <- render_gt(make_scoreboard_table(team_points, teams, week(), season))
  output$week_standings_table <- render_gt(make_week_standings_table(team_points, historical_odds, teams, week(), season))
  output$top_performers_table <- render_gt(make_top_performers_table(player_weeks, teams, week(), season))

  ### MVPs ----------------------------------------------------------------------------------------------
  output$all_stars_table <- render_gt({
    wk <- if(input$mvp_scope == 'season') NA else as.numeric(input$mvp_scope)
    make_all_stars_table(all_stars, teams, wk, season)
  })
  output$best_games_table <- render_gt(make_best_games_table(player_weeks, teams, season))
  output$position_leaders_table <- render_gt(make_position_leaders_table(player_weeks, teams, input$mvp_pos, season))
  output$efficiency_table <- render_gt(make_efficiency_table(team_points, teams, season))

})
