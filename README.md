# Home Energy Coach

**When should I run the washing machine tomorrow?** For students sharing a flat, shifting a load of laundry by a few hours is often easier than changing appliances. Home Energy Coach helps flatmates plan around the changing carbon intensity of Germany’s electricity grid, choose energy-saving habits and track them together.

We built this prototype as a team project in the **M.Sc. High Integrity Systems** programme at Frankfurt University of Applied Sciences. **[Asif Newaz](https://github.com/Asifnewaz)** led the iOS and UX work and developed the Green Hours forecasting experiments in R.

## Green Hours

The forecast estimates the CO₂ intensity of electricity for each hour of the next day. Green Hours compares all 22 possible three-hour windows within that day and picks the one with the lowest average intensity. In the example below, that’s **9 pm to midnight**.

![Example forecast for 7 December 2026. The green line falls through the evening, reaching the lowest three-hour average between 21:00 and midnight.](Software/r_analysis/figures/05b_tomorrow_forecast.png)

### How well did it work?

We compared **8,760 hourly predictions over 365 days** with carbon intensity estimates based on recorded generation. We also checked how often the suggested three-hour window started within an hour of the best window in hindsight.

| Forecast method | Mean absolute error (g CO₂/kWh) ↓ | Start within one hour of the best time ↑ |
| --- | ---: | ---: |
| Repeat the latest available value for each hour | 86.5 | 68.2% |
| Historical patterns alone (MSTL + ARIMA) | 78.1 | 76.7% |
| Day-ahead forecasts and calendar data, with ARIMA errors | **28.8** | **89.9%** |

The biggest improvement came from using forecasts of tomorrow’s wind generation, solar generation and electricity demand. The final regression model reduced hourly error by **67%** compared with repeating the latest hourly values. Its suggested start time was within one hour of the best time on **328 of 365 days**.

We estimated hourly carbon intensity from [SMARD](https://www.smard.de/) generation data and emission factors. The rolling backtest used eight weeks of history at a time. We also used those 365 days to select the model, so results on a new year may be less favourable. We haven’t measured how much CO₂ households actually saved.

[Model code](Software/r_analysis/05_regression.R) · [Results for all models](Software/r_analysis/results/06_final_metrics.csv) · [Reproduction steps and limitations](Software/r_analysis/AUDIT_GUIDE.md)

## How the prototype fits together

| Component | What it does |
| --- | --- |
| [iOS app](Software/mobile/iOS/HomeEnergyCoach/) · Swift and UIKit | Guides flatmates through setup, habit selection and check-ins. The [Green Hours screen](Software/mobile/iOS/HomeEnergyCoach/HomeEnergyCoach/Features/Habits/Controller/GreenHoursViewController.swift) shows the hourly chart and suggested time. |
| [REST API](Software/backend/API_REFERENCE.md) · Python and FastAPI | Manages household profiles, plans and check-ins. It calls the R service and stores results in [MySQL or MariaDB](Software/backend/DATABASE.md). |
| [Analytics service](r_service/plumber.R) · R and plumber | Runs scheduled analysis and serves forecast snapshots, habit recommendations and adherence trends. |

**Integration status.** The iOS prototype uses [sample data](Software/mobile/iOS/HomeEnergyCoach/HomeEnergyCoach/Features/Habits/Model/MainAppContent.swift). The figures above come from the [R experiments](Software/r_analysis/), which can be reviewed independently of the app and the running service.

## Try the API locally

From the repository root on macOS or Linux, start the API with in-memory storage. You can browse the habit catalogue without setting up MySQL or the R service.

```bash
cd Software/backend
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
HEC_STORE=memory python -m uvicorn app.main:app
```

Open the [habit catalogue](http://127.0.0.1:8000/v1/habits) or explore the [interactive API docs](http://127.0.0.1:8000/docs). In-memory data resets when the server stops. See the [backend guide](Software/backend/README.md) for database setup and tests.
