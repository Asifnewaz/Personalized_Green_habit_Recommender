// Recorded from the FastAPI backend (`Software/backend`) with its test R service on 24 Nov 2026.
// Record again when the API changes, so these tests keep proving the real contract. Tokens are placeholders.

enum APIFixtures {
    static let auth = #"""
    {"access_token": "test-access-token", "refresh_token": "test-refresh-token", "expires_in": 900, "user": {"id": "u_ab0831f652e15ed2", "name": "Lena", "has_profile": false, "wg_id": null}}
    """#

    static let refresh = #"""
    {"access_token": "test-access-token", "refresh_token": "test-refresh-token", "expires_in": 900, "user": {"id": "u_ab0831f652e15ed2", "name": "Lena", "has_profile": true, "wg_id": "wg_fa0ac14875fb76c6"}}
    """#

    static let validation = #"""
    {"type": "https://hec.example/errors/validation_failed", "title": "Validation failed", "status": 422, "code": "validation_failed", "detail": "Request validation failed.", "errors": [{"field": "email", "code": "email_invalid"}, {"field": "password", "code": "password_too_short"}]}
    """#

    static let emailTaken = #"""
    {"type": "https://hec.example/errors/email_taken", "title": "Conflict", "status": 409, "code": "email_taken", "detail": "An account with this email already exists.", "errors": [{"field": "email", "code": "email_taken"}]}
    """#

    static let unauthorized = #"""
    {"type": "https://hec.example/errors/invalid_token", "title": "Unauthorized", "status": 401, "code": "invalid_token", "detail": "Token is invalid or expired."}
    """#

    static let refreshReused = #"""
    {"type": "https://hec.example/errors/invalid_refresh_token", "title": "Unauthorized", "status": 401, "code": "invalid_refresh_token", "detail": "Sign in again."}
    """#

    static let gridNotReady = #"""
    {"type": "https://hec.example/errors/grid_data_not_ready", "title": "Service unavailable", "status": 503, "code": "grid_data_not_ready", "detail": "No CO2 intensity data for this date yet."}
    """#

    static let noWG = #"""
    {"type": "https://hec.example/errors/no_wg", "title": "Not found", "status": 404, "code": "no_wg", "detail": "You are not in a WG."}
    """#

    static let planSummary = #"""
    {"user_type": null, "headline": "Your plan starts with: Lower the thermostat by 1°C.", "explanation": "Ranked for your home by the R recommender.", "footprint_kg_per_month": null, "similar_wgs_kg_per_month": null, "first_habits": [{"code": "H05", "title": "Lower the thermostat by 1°C", "strength": 3, "reason": {"reason_code": "r_recommender", "params": {"co2_kg_per_year": 120.0}, "text": "High impact for your flat setup: ~120 kg CO2 per year (estimated)."}, "savings": {"co2_kg_per_month": 10.0}}, {"code": "H01", "title": "Run laundry in green hours", "strength": 2, "reason": {"reason_code": "r_recommender", "params": {"co2_kg_per_year": 13.0}, "text": "Moving this to tomorrow's green window saves ~13 kg CO2 per year (estimated)."}, "savings": {"co2_kg_per_month": 1.08}}, {"code": "H07", "title": "Stoßlüften instead of a tilted window", "strength": 1, "reason": {"reason_code": "r_recommender", "params": {"co2_kg_per_year": 90.0}, "text": "Air"}, "savings": {"co2_kg_per_month": 7.5}}], "model_source": "hand_set_weights_fallback", "fallback": false}
    """#

    static let plan = #"""
    {"next": {"code": "H05", "title": "Lower the thermostat by 1°C", "category": "reduction", "topic": "heating", "reasons": [{"reason_code": "r_recommender", "params": {"co2_kg_per_year": 120.0}, "text": "High impact for your flat setup: ~120 kg CO2 per year (estimated)."}], "impact": null, "effort": 2, "timing": null}, "alternatives": [{"code": "H01", "title": "Run laundry in green hours", "detail": "Timing · laundry", "fit": 2}, {"code": "H07", "title": "Stoßlüften instead of a tilted window", "detail": "Reduction · heating", "fit": 1}, {"code": "H02", "title": "Dishwasher in green hours", "detail": "Timing · dishwasher", "fit": 1}], "statuses": {"H05": "next"}}
    """#

    static let planActive = #"""
    {"next": {"code": "H07", "title": "Stoßlüften instead of a tilted window", "category": "reduction", "topic": "heating", "reasons": [{"reason_code": "r_recommender", "params": {"co2_kg_per_year": 90.0}, "text": "Air"}, {"reason_code": "pairs_with", "params": {"code": "H05"}, "text": "Pairs with H05 · Lower the thermostat by 1°C"}], "impact": null, "effort": 2, "timing": null}, "alternatives": [{"code": "H02", "title": "Dishwasher in green hours", "detail": "Timing · dishwasher", "fit": 1}, {"code": "H03", "title": "Charge devices in green hours", "detail": "Timing · electronics", "fit": 1}, {"code": "H04", "title": "Batch cooking", "detail": "Timing · cooking", "fit": 1}], "statuses": {"H01": "active", "H05": "active", "H07": "next"}}
    """#

    static let habits = #"""
    {"version": "2026-12-06", "habits": [{"code": "H01", "title": "Run laundry in green hours", "category": "timing", "topic": "laundry", "effort": 2, "impact": null, "savings": null, "metric": "loads in green hours", "pairs_with": ["H12"]}, {"code": "H02", "title": "Dishwasher in green hours", "category": "timing", "topic": "dishwasher", "effort": 1, "impact": null, "savings": null, "metric": "runs in green hours", "pairs_with": []}, {"code": "H03", "title": "Charge devices in green hours", "category": "timing", "topic": "electronics", "effort": 1, "impact": null, "savings": null, "metric": "charges in green hours", "pairs_with": []}, {"code": "H04", "title": "Batch cooking", "category": "timing", "topic": "cooking", "effort": null, "impact": null, "savings": null, "metric": "cooking sessions in green hours", "pairs_with": []}, {"code": "H05", "title": "Lower the thermostat by 1°C", "category": "reduction", "topic": "heating", "effort": 2, "impact": null, "savings": null, "metric": "days at the lower set point", "pairs_with": ["H07"]}, {"code": "H07", "title": "Stoßlüften instead of a tilted window", "category": "reduction", "topic": "heating", "effort": 2, "impact": null, "savings": null, "metric": "days aired with Stoßlüften", "pairs_with": ["H05"]}, {"code": "H08", "title": "Doors closed between heated and unheated rooms", "category": "reduction", "topic": "heating", "effort": null, "impact": null, "savings": null, "metric": "days with doors closed", "pairs_with": []}, {"code": "H09", "title": "Shorter showers", "category": "reduction", "topic": "hot water", "effort": 3, "impact": null, "savings": null, "metric": "short showers", "pairs_with": []}, {"code": "H12", "title": "Wash at 30°C, full loads", "category": "reduction", "topic": "laundry", "effort": null, "impact": null, "savings": null, "metric": "full loads at 30°C", "pairs_with": ["H01"]}, {"code": "H14", "title": "Power strips off at night", "category": "reduction", "topic": "electronics", "effort": 1, "impact": null, "savings": null, "metric": "nights with strips off", "pairs_with": []}, {"code": "H17", "title": "Swap remaining bulbs for LEDs", "category": "one_time", "topic": null, "effort": 1, "impact": null, "savings": null, "metric": null, "pairs_with": []}, {"code": "H18", "title": "Smart power strip or timer plug", "category": "one_time", "topic": null, "effort": 2, "impact": null, "savings": null, "metric": null, "pairs_with": ["H14"]}, {"code": "H19", "title": "Check the fridge seals", "category": "one_time", "topic": null, "effort": null, "impact": null, "savings": null, "metric": null, "pairs_with": []}, {"code": "H20", "title": "Bleed the radiators", "category": "one_time", "topic": null, "effort": 2, "impact": null, "savings": null, "metric": null, "pairs_with": []}, {"code": "H21", "title": "Choose a green electricity tariff", "category": "one_time", "topic": null, "effort": null, "impact": null, "savings": null, "metric": null, "pairs_with": []}, {"code": "H22", "title": "Agree on a WG energy agreement", "category": "one_time", "topic": null, "effort": 1, "impact": null, "savings": null, "metric": null, "pairs_with": []}]}
    """#

    static let habitDetail = #"""
    {"code": "H01", "status": "active", "started_on": "2026-11-24", "automaticity": null, "day": 1, "typical_days": 66, "check_ins": {"week_starts": ["2026-11-02", "2026-11-09", "2026-11-16", "2026-11-23"], "grid": [["none", "none", "none", "none", "none", "none", "none"], ["none", "none", "none", "none", "none", "none", "none"], ["none", "none", "none", "none", "none", "none", "none"], ["none", "done", "none", "none", "none", "none", "none"]]}, "reminder_stages": [{"frequency_per_week": 3, "period": "weeks_1_2", "is_current": true}, {"frequency_per_week": 1, "period": "now", "is_current": false}, {"frequency_per_week": 0, "period": "soon", "is_current": false}], "adherence": null, "effect": null}
    """#

    static let checkIn = #"""
    {"state": "done", "co2_saved_kg": 0.25, "streak": 1}
    """#

    static let grid = #"""
    {"date": "2026-11-24", "timezone": "Europe/Berlin", "kind": "forecast", "source": "SMARD", "generated_at": "2026-11-23T18:05:00+01:00", "grams_per_kwh": [380, 380, 380, 380, 380, 380, 380, 380, 380, 380, 380, 380, 180, 180, 180, 380, 380, 380, 380, 380, 380, 380, 380, 380]}
    """#

    static let greenHours = #"""
    {"date": "2026-11-24", "window": null, "suggestions": []}
    """#

    static let greenHoursShared = #"""
    {"date": "2026-11-24", "window": {"start_hour": 12, "end_hour": 15, "mean_grams_per_kwh": 180}, "suggestions": [{"code": "H01", "title": "Laundry", "detail": "Green window 12:00–15:00", "time": "12:00"}]}
    """#

    static let profile = #"""
    {"household_size": 3, "flat_size": "50_to_80", "yearly_kwh": null, "hot_water": "central_boiler", "shower_duration": "5_to_10", "heating": "gas_central", "appliances": ["washer", "dishwasher", "oven"], "laundry_loads_per_week": 2, "dishwasher_runs_per_week": 3, "home_slots": null, "washer_has_delay_timer": false, "focus_areas": ["cutting_co2"], "nudge_frequency": "few_times_a_week", "postcode_region": "60", "created_on": "2026-11-24", "updated_at": "2026-11-24T12:00:00+01:00"}
    """#

    static let profileShared = #"""
    {"household_size": 3, "flat_size": "50_to_80", "yearly_kwh": null, "hot_water": "central_boiler", "shower_duration": "5_to_10", "heating": "gas_central", "appliances": ["washer", "dishwasher", "oven"], "laundry_loads_per_week": 2, "dishwasher_runs_per_week": 3, "home_slots": [{"part": "midday", "days": "weekdays"}], "washer_has_delay_timer": false, "focus_areas": ["cutting_co2"], "nudge_frequency": "few_times_a_week", "postcode_region": "60", "created_on": "2026-11-24", "updated_at": "2026-11-24T12:00:00+01:00"}
    """#

    static let dashboardEmpty = #"""
    {"user_name": "Lena", "wg_name": null, "weekly_change_kg": -0.0, "improvement_vs_last_week": null, "daily_kg": [0.0, 0.0, null, null, null, null, null], "green_window": null, "habit_in_progress": null, "next_habit": null}
    """#

    static let dashboard = #"""
    {"user_name": "Lena", "wg_name": null, "weekly_change_kg": -0.25, "improvement_vs_last_week": null, "daily_kg": [0.0, 0.25, null, null, null, null, null], "green_window": {"ends_at": "15:00", "starts_at": "12:00", "habit_code": "H01", "habit_short_name": "laundry"}, "habit_in_progress": {"code": "H01", "title": "Run laundry in green hours", "day": 1, "automaticity": null, "typical_days": 66}, "next_habit": {"code": "H02", "short_name": "dishwasher", "reason": {"reason_code": "rule_based_fallback", "params": {}, "text": "Suggested while the personalised ranking is unavailable"}}}
    """#

    static let quickWins = #"""
    {"done_count": 1, "total": 6, "items": [{"code": "H17", "title": "Swap remaining bulbs for LEDs", "detail": null, "done": true, "done_at": "2026-11-24", "done_week": 1}, {"code": "H18", "title": "Smart power strip or timer plug", "detail": "Automates the standby habit", "done": false}, {"code": "H19", "title": "Check the fridge seals", "detail": "Leaky seals waste cooling", "done": false}, {"code": "H20", "title": "Bleed the radiators", "detail": null, "done": false}, {"code": "H21", "title": "Choose a green electricity tariff", "detail": "One decision, big impact", "done": false, "badge": "biggest_impact"}, {"code": "H22", "title": "Agree on a WG energy agreement", "detail": "Makes habits shared", "done": false, "opens_wg": true}]}
    """#

    static let wg = #"""
    {"id": "wg_fa0ac14875fb76c6", "name": "Sonnenhof", "invite_code": "BLATT-99", "members": [{"id": "u_ab0831f652e15ed2", "name": "Lena", "avatar_color": "green_soft", "is_me": true}, {"id": "u_a0935ceec1902eb2", "name": "Jonas", "avatar_color": "lime", "is_me": false}], "challenge": {"month": "2026-11", "ends_on": "2026-11-30", "days_left": 6, "habit_code": "H01", "title": "30 loads in green hours", "goal": 30, "total": 1, "contributions": [{"member_id": "u_ab0831f652e15ed2", "count": 1}]}, "agreement": {"code": "H22", "rules": [{"text": "Laundry only in green hours", "habit_code": "H01"}], "signed_by": ["u_ab0831f652e15ed2"]}}
    """#

    static let impact = #"""
    {"weeks": 1, "co2_saved_kg": 0.2, "automatic_habits": 0, "habits_in_progress": 2, "quick_wins": {"done": 1, "total": 6}, "comparisons": [], "user_type": null}
    """#

    static let settings = #"""
    {"share_progress_with_wg": true, "improve_recommendations": false, "reminders": true}
    """#

    static let greenSoftware = #"""
    {"sprints": [], "metrics": [{"icon": "cpu", "title": "CPU per request", "unit": "ms", "change": null, "value": 0.75}, {"icon": "cloud", "title": "Response size", "unit": "KB", "change": null, "value": 0.34}, {"icon": "zap", "title": "Requests measured", "unit": "requests", "change": null, "value": 32}], "changes": ["R models run in one nightly batch, not per request", "SMARD data cached once a day", "Small payloads, no autoplay media"]}
    """#
}
