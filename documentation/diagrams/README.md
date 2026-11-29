# UML diagrams – Home Energy Coach

| Diagram | Image | Shows |
|---|---|---|
| Use case | `use_case_diagram.png` / `.svg` | Actors (student, WG member, scheduler, SMARD, R batch) and 24 use cases with «include»/«extend» |
| Activity | `activity_diagram.png` / `.svg` | Onboarding → plan → daily habit loop, in swimlanes (student, iOS app, backend, R) |
| Class | `class_diagram.png` / `.svg` | Domain model from `Software/backend/API_REQUIREMENTS.md` §4 and §7 |
| Sequence | `sequence_diagram.png` / `.svg` | Questionnaire → first plan → start habit → green-hour reminder, incl. the 503 "forecast not ready" case |

- `src/*.py` draw the images (Python + matplotlib): `cd src && python3 usecase.py` etc.
- `plantuml/*.puml` hold the same diagrams as PlantUML text, for editing in VS Code / IntelliJ / planttext.com.

The backend is drawn generically as "Backend API": the tech-stack doc (Go, R as nightly batch) and the API doc (FastAPI + plumber) still disagree, and the diagrams follow the newer tech-stack doc (R results are precomputed; the API only looks them up).
