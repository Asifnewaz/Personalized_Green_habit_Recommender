# Habit-relevance survey

The survey collects the training and test data for the **relevance model** in the proposal (Section V, Table VII): each respondent's profile plus a 1–5 rating of the 12 habits. Profile questions match the app's onboarding quiz (`PlanSetupDraft.swift`), so the model uses the same features in the survey and in the app.

| File | What it is |
| --- | --- |
| `index.html` | The survey page. Mobile-first, no sign-in, about 5 minutes. |
| `apps-script.gs` | Google Apps Script that saves every response as one row in a Google Sheet. |

**Target:** at least 30 respondents. Open in Sprint 3, close at the Sprint 4 Review (18 Dec).

## How data is collected

```
respondent's browser ──POST (JSON)──▶ Google Apps Script web app ──append row──▶ Google Sheet "responses"
```

No backend of ours is needed, the sheet is private to the team, and responses arrive in real time.

## Setup (about 10 minutes, once)

1. **Create the sheet.** In Google Drive create a new Google Sheet, e.g. *HEC habit survey – responses*. Share it only with the team.
2. **Add the script.** In the sheet open *Extensions → Apps Script*, delete the sample code, paste the content of `apps-script.gs` and save.
3. **Deploy it.** *Deploy → New deployment → Select type: Web app*.
   - *Execute as:* **Me**
   - *Who has access:* **Anyone** (respondents are not signed in)
   - Click *Deploy*, allow the permissions, and copy the **Web app URL** (ends in `/exec`).
4. **Connect the page.** In `index.html`, in the `CONFIG` block near the top of the script, set
   - `SUBMIT_URL` to the web-app URL,
   - `CONTACT` to the team's contact e-mail,
   - `DELETION` to the date the data will be deleted, if not 31 March 2027.
5. **Test.** Open the page, fill it in, send it, and check that a row appears in the `responses` sheet. Delete test rows before sharing.

With `SUBMIT_URL` left empty, the page runs in test mode and downloads the answers as a JSON file instead of sending them.

## Sharing the survey

The page is one static file, so any static host works. The simplest is **GitHub Pages** from this repository:
*Settings → Pages → Deploy from branch*, choose the branch and folder, and share the resulting `…github.io/…/survey/` link (or a QR code) in student groups, lectures and with flatmates.

## Data format

One row per respondent. All columns are created automatically from the first response.

| Column(s) | Values |
| --- | --- |
| `respondent_id` | random UUID |
| `submitted_at`, `survey_version`, `duration_sec` | ISO time, `1.0`, seconds spent |
| `consent_age`, `consent_use` | always `TRUE` (other responses are rejected) |
| `living` | `wg`, `dorm`, `alone`, `partner_family`, `other` |
| `occupation` | `student`, `working`, `both`, `other` |
| `household_size` | `1`–`5`, `6` = 6 or more |
| `flat_size` | `under50`, `50_80`, `80_110`, `over110`, `not_sure` |
| `bill` | `shared_split`, `own`, `in_rent`, `not_sure` |
| `heating` | `gas_central`, `district`, `electric_heaters`, `heat_pump`, `not_sure` |
| `room_thermostat` | `yes`, `no`, `not_sure` |
| `hot_water` | `central_boiler`, `electric_instant`, `electric_tank`, `not_sure` |
| `shower_duration` | `under5`, `5_10`, `over10` |
| `has_<appliance>` | `TRUE`/`FALSE` for washer, dishwasher, dryer, oven, gaming_pc, e_bike_scooter, fan_heater, freezer |
| `laundry_loads_week`, `washer_delay_timer`, `dishwasher_runs_week` | numbers / `TRUE`/`FALSE`; empty without that appliance |
| `home_<weekday\|weekend>_<morning\|midday\|afternoon\|evening\|night>` | `TRUE`/`FALSE`, 10 columns |
| `rate_H01` … `rate_H22` | `1`–`5`, `already`, `not_possible` (12 habit columns) |
| `focus_<cutting_co2\|saving_money\|with_my_wg\|seeing_progress>` | `TRUE`/`FALSE` |
| `would_use_app` | `yes`, `maybe`, `no`, or empty |

### Rating labels for the model

- `4`, `5` → **relevant** (positive label)
- `1`, `2`, `3` → not relevant
- `already` → respondent already does it; keep as a separate group (exclude from training, or treat as relevant in a sensitivity check)
- `not_possible` → not eligible; use to check the rule-based eligibility filter, not as a negative label

## Loading in R

Download the sheet as CSV (*File → Download → CSV*) or read it with `googlesheets4`, then reshape to one row per respondent–habit pair:

```r
library(tidyverse)

raw <- read_csv("responses.csv")

pairs <- raw |>
  pivot_longer(starts_with("rate_"), names_to = "habit", names_prefix = "rate_",
               values_to = "answer") |>
  mutate(
    eligible = answer != "not_possible",
    already  = answer == "already",
    rating   = suppressWarnings(as.integer(answer)),
    relevant = rating >= 4
  )

train <- pairs |> filter(eligible, !already, !is.na(rating))
count(train, relevant)   # class balance
n_distinct(train$respondent_id)
```

`train` is the input for the logistic regression (`glm(relevant ~ …, family = binomial)`), with cross-validation folds grouped by `respondent_id`.

## Privacy

- No name, e-mail, address or IP address is stored; the page asks only the questions above.
- Respondents confirm they are 18 or older and agree to the use described on the page.
- Keep the sheet private to the team, and delete it at the date stated on the page.
