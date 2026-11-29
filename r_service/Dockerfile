FROM rocker/r-ver:4.4.2

RUN apt-get update && apt-get install -y --no-install-recommends \
    libcurl4-openssl-dev \
    libssl-dev \
    libxml2-dev \
    libsodium-dev \
    zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*

# Install only the CRAN packages actually used by r_service/
RUN R -e "install.packages(c( \
    'plumber', 'jsonlite', 'dplyr', 'tidyr', 'readr', 'purrr', \
    'lubridate', 'httr2', 'forecast', 'here', 'testthat' \
    ), repos = 'https://cloud.r-project.org/')"

WORKDIR /app
COPY . /app/r_service
RUN touch /app/.here && mkdir -p /app/r_service/models /app/r_service/outputs

# Persist trained models (relevance_glm.rds) and nightly forecast outputs across rebuilds
VOLUME ["/app/r_service/models", "/app/r_service/outputs"]

EXPOSE 8001

CMD ["R", "-e", "plumber::pr('/app/r_service/plumber.R') |> plumber::pr_run(host = '0.0.0.0', port = 8001)"]
