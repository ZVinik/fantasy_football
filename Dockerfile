FROM rocker/shiny:4.2.3
RUN install2.r rsconnect shiny shinythemes shinycssloaders gt dplyr tidyr readr purrr glue ggplot2 ggsci scales
WORKDIR /home/tmt_fantasy_football
COPY app app
COPY deploy.R deploy.R
CMD Rscript deploy.R
