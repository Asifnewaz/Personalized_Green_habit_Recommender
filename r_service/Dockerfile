FROM rocker/r-ver:4.4.2

RUN apt-get update && apt-get install -y --no-install-recommends \
    libcurl4-openssl-dev \
    libssl-dev \
    libxml2-dev \
    libsodium-dev \
    zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*

RUN R -e "install.packages(c( \
    'plumber', 'jsonlite', 'dplyr', 'tidyr', 'readr', \
    'lubridate', 'httr2', 'tsibble', 'feasts', 'fable', \
    'forecast', 'here', 'testthat' \
    ), repos = 'https://cloud.r-project.org/')"

WORKDIR /app
COPY . /app/r_service
RUN touch /app/.here

EXPOSE 8001

CMD ["R", "-e", "plumber::pr('/app/r_service/plumber.R') |> plumber::pr_run(host = '0.0.0.0', port = 8001)"]