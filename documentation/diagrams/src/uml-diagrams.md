# UML diagrams – Home Energy Coach

Four UML diagrams for the HIS project (made 29 Nov 2026). Images (PNG + SVG) and drawing scripts live in the repo at `Green_habit_recommender/documentation/diagrams/`. This doc holds the same diagrams as PlantUML text: paste a block into planttext.com, or open it in VS Code / IntelliJ with the PlantUML plugin, to render or edit it.

| Diagram | Shows |
|---|---|
| Use case | Actors (student, WG member, scheduler, SMARD, R batch) and 24 use cases with «include»/«extend» |
| Activity | Onboarding → plan → daily habit loop, in swimlanes (student, iOS app, backend, R) |
| Class | Domain model from `Software/backend/API_REQUIREMENTS.md` §4 and §7 |
| Sequence | Questionnaire → first plan → start habit → green-hour reminder, incl. the 503 "forecast not ready" case |

Note: the backend is drawn as a generic "Backend API". The tech-stack doc (Go, R as a nightly batch) and the API doc (FastAPI + live R/plumber) still disagree; the diagrams follow the tech-stack doc (R results are precomputed, the API only looks them up).

## Use case diagram

```plantuml
@startuml use_case
left to right direction
title Use case diagram – Home Energy Coach
actor "Student / renter" as Student
actor "WG member" as Member
actor "Scheduler «timer»" as Scheduler
actor "SMARD\n«external system»" as SMARD
actor "R analytics batch\n«system»" as R
Member --|> Student
rectangle "Home Energy Coach (iOS app + backend)" {
  usecase "Create account" as UC1
  usecase "Join WG with invite code" as UC2
  usecase "Log in" as UC3
  usecase "Log in with Face ID" as UC3b
  usecase "Complete home questionnaire (O1–O6)" as UC4
  usecase "Get personalised plan" as UC5
  usecase "View dashboard" as UC6
  usecase "View Green Hours forecast" as UC7
  usecase "Start or dismiss a habit" as UC8
  usecase "See why a habit is recommended" as UC9
  usecase "Check in a habit" as UC10
  usecase "Receive green-hour reminder" as UC11
  usecase "Tick off quick wins" as UC12
  usecase "View impact" as UC13
  usecase "Manage privacy & data" as UC14
  usecase "Export my data" as UC14a
  usecase "Delete my account" as UC14b
  usecase "View app's own green-software footprint" as UC15
  usecase "Create WG / rotate invite code" as UC16
  usecase "Sign WG agreement" as UC17
  usecase "Follow WG challenge" as UC18
  usecase "Ingest SMARD grid data" as UC19
  usecase "Forecast tomorrow's grid CO₂" as UC20
  usecase "Run nightly analysis" as UC21
}
Student -- UC1
Student -- UC3
Student -- UC4
Student -- UC6
Student -- UC7
Student -- UC8
Student -- UC10
Student -- UC11
Student -- UC12
Student -- UC13
Student -- UC14
Student -- UC15
Member -- UC16
Member -- UC17
Member -- UC18
UC2 .> UC1 : <<extend>>
UC3b .> UC3 : <<extend>>
UC4 .> UC5 : <<include>>
UC9 .> UC8 : <<extend>>
UC14a .> UC14 : <<extend>>
UC14b .> UC14 : <<extend>>
UC19 .> UC20 : <<include>>
UC19 -- Scheduler
UC21 -- Scheduler
UC19 -- SMARD
UC20 -- R
UC21 -- R
@enduml
```

## Activity diagram

```plantuml
@startuml activity
title Activity diagram – onboarding and daily habit loop
|Student / renter|
start
:Open the app;
if (account?) then ([no])
  :Create account (+ optional WG invite code);
else ([yes])
  :Log in (password or Face ID);
endif
|Backend API (+ PostgreSQL)|
:Verify credentials or create user,
join WG if invite code is valid,
issue JWT + refresh token;
|iOS app|
if (profile saved?) then ([no])
  :Show questionnaire O1–O6;
  :Keep home hours on phone,
  send answers (PUT /me/profile);
  |Backend API (+ PostgreSQL)|
  :Store profile (postcode → region only);
  :Nearest k-means centroid → user type,
  rank habits (rules + collaborative filtering + association rules);
  note right: Uses results the nightly R batch\n(cleanest hour) stored in PostgreSQL
  |iOS app|
  :Show plan: user type, CO₂ estimate, first 3 habits;
else ([yes])
endif
:Show Home dashboard and next recommended habit;
|Student / renter|
repeat :Choose the next habit;
repeat while (start it?) is ([not now]) not ([start])
|Backend API (+ PostgreSQL)|
:Set habit active (POST /me/plan/habits/{code}/start);
|iOS app|
:Get 24 h CO₂ forecast,
green window = forecast ∩ home hours (on the phone);
:Schedule local reminder for the green window;
|Student / renter|
repeat :Get reminder, do the habit, check in;
  |Backend API (+ PostgreSQL)|
  :Save check-in: done (green hour) or partial,
  recompute habit strength;
  |iOS app|
repeat while (habit automatic?) is ([not yet] next day) not ([yes])
:Mark habit automatic, fade reminders;
note right: Next habit: the flow restarts\nat "Choose the next habit"
stop
@enduml
```

## Class diagram

```plantuml
@startuml class
title Class diagram – Home Energy Coach domain model
hide empty members
class User {
  id: UUID
  name: String
  email: String
  passwordHash: String
  termsVersion: String
  consentAt: DateTime
  --
  register(...)
  logIn(email, password)
  exportData(): JSON
  deleteAccount()
}
class PrivacySettings {
  shareProgressWithWG: Bool
  improveRecommendations: Bool
  reminders: Bool
}
class HouseholdProfile {
  householdSize: Int
  flatSize: FlatSize
  postcodeRegion: String
  yearlyKwh: Int [0..1]
  hotWater: HotWaterSystem
  showerDuration: ShowerDuration
  heating: HeatingSystem
  appliances: Appliance [*]
  focus: CoachFocus [*]
  nudgeFrequency: NudgeFrequency
  --
  estimateCO2(): Double
}
class UserType <<k-means cluster>> {
  name: String
  centroid: Double [*]
  modelVersion: String
}
class HomeHours <<stored on phone only>> {
  dayType: DayType
  dayParts: DayPart [*]
}
class UserHabit {
  status: HabitStatus
  startedOn: Date
  dismissedUntil: Date [0..1]
  automaticity: Double
  --
  start()
  dismiss(until: Date)
  habitStrength(): Double
}
class CheckIn {
  date: Date
  occurredAt: DateTime
  state: CheckInState
}
class Habit {
  code: String (H01–H22)
  title: String
  category: HabitCategory
  effort: 1..3
  impact: 1..3
  co2SavingKgPerYear: Double
}
class Recommendation {
  rank: Int
  adoptionProbability: Double
  createdAt: DateTime
  modelVersion: String
}
class Reason {
  reasonCode: String
  params: Map
  text: String
}
class WG {
  id: UUID
  name: String
  inviteCode: String
  --
  rotateInviteCode()
  totalCO2Saved(): Double
}
class WGMembership <<association class>> {
  joinedAt: DateTime
  avatarColor: String
}
class WGAgreement {
  rules: String [*]
  version: Int
  signedBy: User [*]
  --
  sign(user: User)
}
class WGChallenge {
  month: YearMonth
  targetKgCO2: Double
  progressKgCO2: Double
  --
  close()
}
class GridIntensity {
  date: Date
  hour: 0..23
  gramsCO2PerKWh: Double
  kind: actual | forecast
  source: "SMARD"
}
class GreenWindow <<computed on phone>> {
  start: DateTime
  end: DateTime
  avgGramsCO2PerKWh: Double
  --
  compute(forecast, homeHours)
}
enum HabitCategory {
  timing
  reduction
  one_time
}
enum HabitStatus {
  next
  active
  automatic
  dismissed
}
enum CheckInState {
  none
  done
  partial
}
enum DayPart {
  morning
  midday
  afternoon
  evening
  night
}

User "1" *-- "1" PrivacySettings
User "1" *-- "0..1" HouseholdProfile
User "1" *-- "1" HomeHours
User "1" *-- "0..*" UserHabit
User "1" --> "0..*" Recommendation : receives
User "1..*" -- "0..1" WG : member of
(User, WG) .. WGMembership
WG "1" *-- "0..1" WGAgreement
WG "1" *-- "0..*" WGChallenge
HouseholdProfile "*" --> "1" UserType : classified as
UserHabit "1" *-- "0..*" CheckIn
UserHabit "*" --> "1" Habit : tracks
Recommendation "*" --> "1" Habit : recommends
Recommendation "1" *-- "1..*" Reason
Habit "0..*" -- "0..*" Habit : pairs with (association rules)
GreenWindow ..> HomeHours : <<use>>
GreenWindow ..> GridIntensity : <<use>>
@enduml
```

## Sequence diagram

```plantuml
@startuml sequence
title Sequence diagram – questionnaire → personal plan → start habit → green-hour reminder
actor Student
participant ":iOS app" as App
participant ":Backend API" as API
database ":PostgreSQL" as DB
participant ":R analytics batch" as R
ref over DB, R : nightly batch (earlier, in the cleanest hour):\nwrite centroids, habit ranking per type, tomorrow's CO₂ forecast
Student -> App : answer questionnaire O1–O6
activate App
App -> App : keep home hours on the phone
App -> API : PUT /me/profile (answers)
activate API
API -> DB : save profile (postcode → region)
DB --> API : ok
API -> DB : read k-means centroids
DB --> API : centroids
API -> API : nearest centroid → user type
API -> DB : read habit ranking for user type
DB --> API : ranked habits + reasons
API --> App : 200 plan (user type, CO₂ estimate, first 3 habits)
deactivate API
App --> Student : show "Your plan" (O7)
deactivate App
Student -> App : tap "Start habit" on H07
activate App
App -> API : POST /me/plan/habits/H07/start
activate API
API -> DB : insert user_habit (status = active)
DB --> API : ok
API --> App : 200 OK
deactivate API
deactivate App
App -> API : GET /grid/intensity?date=tomorrow (If-None-Match)
activate App
activate API
alt forecast ready
  API -> DB : read cached forecast
  DB --> API : 24 hourly g CO₂/kWh values
  API --> App : 200 forecast (or 304 Not Modified)
else not ready yet
  API --> App : 503 Service Unavailable + Retry-After
  App -> App : reuse last forecast, retry later
end
deactivate API
App -> App : green window = forecast ∩ home hours
App -> App : schedule local notification
App -> Student : reminder: "Greenest window today 12–15 h"
deactivate App
@enduml
```

