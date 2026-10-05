# TMT Fantasy Football
Scrapes our public ESPN fantasy football league (ID 1938674641) to build advanced stats, playoff simulations, weekly summaries and MVP graphics in an R Shiny app. Forked from [lbenz730/fantasy_baseball](https://github.com/lbenz730/fantasy_baseball) and being ported to football.

## Status
Port in progress:

- [x] Phase 0: strip baseball-specific code, add `config.R`
- [ ] Phase 1: data build (teams, schedule, weekly and positional points, expected standings)
- [ ] Phase 2: playoff/season simulations
- [ ] Phase 3: Shiny app (Stats, Season Simulations, Weekly Summary, MVPs)
- [ ] Phase 4: automation and shinyapps.io deploy

## Layout
* __config.R__: League constants (league ID, team count, playoff format, ESPN lineup slot ids)
* __update_data.R__: Data build
* __helpers.R__: Helper functions
* __data/__: Scraper functions; build output goes to `data/stats/`
* __figures/__: Weekly summary and MVP/best-lineup graphics
* __app/__: Shiny app (`ui.R`, `server.R`, `global.R`)
* __archive/__: Parked code not in use (`chat_bot/`, `win_probability/` for in-matchup win probability models)

## League
10 teams, one division, H2H PPR points. 14-week regular season, 4-team playoff (weeks 15-16), seeded by record then points for.
