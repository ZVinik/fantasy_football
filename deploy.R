### Deploys the app in app/ to shinyapps.io.
###
### In GitHub Actions the account comes from the NAME, TOKEN and SECRET secrets.
### Locally, leave those unset to use the account already configured with rsconnect::setAccountInfo().

library(rsconnect)

account <- Sys.getenv('NAME', unset = 'noname1101')

if(nzchar(Sys.getenv('TOKEN')) && nzchar(Sys.getenv('SECRET'))) {
  setAccountInfo(name = account,
                 token = Sys.getenv('TOKEN'),
                 secret = Sys.getenv('SECRET'))
}

deployApp(appDir = 'app',
          appName = 'tmt_fantasy_football',
          appTitle = 'TMT Fantasy Football',
          account = account,
          forceUpdate = TRUE,
          launch.browser = FALSE)
