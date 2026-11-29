FROM rocker/tidyverse:4.4.2

# Install system libraries required by plumber, forecast, arules, and recommenderlab
RUN apt-get update && apt-get install -y --no-install-recommends \
    libsodium-dev \
    libglpk-dev \
    libgsl-dev \
    && rm -rf /var/lib/apt/lists/*

# Install required CRAN packages via rocker's install2.r
RUN install2.r --error --skipinstalled -n 2 \
    plumber \
    here \
    forecast \
    arules \
    recommenderlab

WORKDIR /app

# Create sentinel .here file at container app root so here::here() resolves to /app
RUN touch /app/.here

# Copy r_service directory into /app/r_service
COPY . /app/r_service

EXPOSE 8001

ENTRYPOINT ["Rscript", "-e", "plumber::pr_run(plumber::pr('/app/r_service/plumber.R'), host = '0.0.0.0', port = 8001)"]