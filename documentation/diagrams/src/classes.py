from common import *
from matplotlib.patches import Rectangle
W, H = 18.8, 17.6
fig, ax = setup(W, H, "Class diagram – Home Energy Coach domain model")
LH, PAD = 0.205, 0.08
C = [0.4, 5.0, 9.6, 14.2]; CW = 3.95
B = {}
def cls(key, col, top, name, attrs, ops=(), stereo=None, fill="white", w=CW, x0=None):
    x0 = C[col] if x0 is None else x0
    nh = LH * (2 if stereo else 1) + 2 * PAD
    ah = LH * max(len(attrs), 1) + 2 * PAD
    oh = LH * len(ops) + 2 * PAD if ops else 0
    h = nh + ah + oh; y = top
    ax.add_patch(Rectangle((x0, top - h), w, h, fc=fill, ec=INK, lw=1.3, zorder=4))
    ax.add_patch(Rectangle((x0, top - nh), w, nh, fc=MINT, ec=INK, lw=1.3, zorder=4))
    if stereo: text(ax, x0 + w / 2, top - PAD - LH * 0.5, stereo, 8, style="italic")
    text(ax, x0 + w / 2, top - nh + PAD + LH * 0.5, name, 9.5, weight="bold")
    y = top - nh - PAD
    for a in attrs: text(ax, x0 + 0.1, y - LH / 2, a, 8.2, ha="left"); y -= LH
    if ops:
        y = top - nh - ah; ax.plot([x0, x0 + w], [y, y], color=INK, lw=1.1, zorder=5); y -= PAD
        for o in ops: text(ax, x0 + 0.1, y - LH / 2, o, 8.2, ha="left"); y -= LH
    B[key] = dict(l=x0, r=x0 + w, t=top, b=top - h, cx=x0 + w / 2, cy=top - h / 2)
    return top - h
def m(x, y, s, **k): text(ax, x, y, s, 8.2, **k)

# Row A
tA = 16.6
cls("priv", 0, tA - 0.3, "PrivacySettings", ["shareProgressWithWG: Bool", "improveRecommendations: Bool", "  (GDPR opt-in, default false)", "reminders: Bool"])
cls("user", 1, tA, "User", ["id: UUID", "name: String", "email: String", "passwordHash: String", "termsVersion: String", "consentAt: DateTime"],
    ["register(...)", "logIn(email, password)", "exportData(): JSON", "deleteAccount()"])
cls("wgm", 2, tA, "WGMembership", ["joinedAt: DateTime", "avatarColor: String"], stereo="«association class»")
cls("wg", 3, tA - 0.3, "WG", ["id: UUID", "name: String", "inviteCode: String"], ["rotateInviteCode()", "totalCO2Saved(): Double"])
# Row B
tB = 12.45
cls("prof", 0, tB, "HouseholdProfile", ["householdSize: Int", "flatSize: FlatSize", "postcodeRegion: String", "yearlyKwh: Int [0..1]",
    "hotWater: HotWaterSystem", "showerDuration: ShowerDuration", "heating: HeatingSystem", "appliances: Appliance [*]",
    "focus: CoachFocus [*]", "nudgeFrequency: NudgeFrequency"], ["estimateCO2(): kg per year"])
cls("uh", 1, tB, "UserHabit", ["status: HabitStatus", "startedOn: Date", "dismissedUntil: Date [0..1]", "automaticity: Double"],
    ["start()", "dismiss(until: Date)", "habitStrength(): Double"])
cls("rec", 2, tB, "Recommendation", ["rank: Int", "adoptionProbability: Double", "createdAt: DateTime", "modelVersion: String"])
cls("agr", 3, tB, "WGAgreement", ["rules: String [*]", "version: Int", "signedBy: User [*]"], ["sign(user: User)"])
# Row C
tC = 8.6
cls("type", 0, tC - 0.35, "UserType", ["name: String  (e.g. “Heating-heavy”)", "centroid: Double [*]", "modelVersion: String"], stereo="«k-means cluster»")
cls("ci", 1, tC, "CheckIn", ["date: Date", "occurredAt: DateTime", "state: CheckInState"])
cls("habit", 2, tC, "Habit", ["code: String  (H01–H22)", "title: String", "category: HabitCategory", "effort: 1..3", "impact: 1..3",
    "co2SavingKgPerYear: Double"])
cls("chal", 3, tC, "WGChallenge", ["month: YearMonth", "targetKgCO2: Double", "progressKgCO2: Double"], ["close()"])
# Row D
tD = 5.15
cls("hh", 0, tD, "HomeHours", ["dayType: DayType", "dayParts: DayPart [*]"], stereo="«stored on phone only»")
cls("gw", 1, tD, "GreenWindow", ["start: DateTime", "end: DateTime", "avgGramsCO2PerKWh: Double"],
    ["compute(forecast, homeHours)"], stereo="«computed on phone»")
cls("grid", 2, tD, "GridIntensity", ["date: Date", "hour: 0..23", "gramsCO2PerKWh: Double", "kind: actual | forecast", "source: “SMARD”"])
cls("reason", 3, tD, "Reason", ["reasonCode: String", "params: Map", "text: String"])
# Enumerations row
tE = 2.0
for i, (n, vals) in enumerate([("HabitCategory", ["timing", "reduction", "one_time"]), ("HabitStatus", ["next", "active", "automatic", "dismissed"]),
                               ("CheckInState", ["none", "done  (in a green hour)", "partial  (outside)"]), ("DayPart", ["morning, midday, afternoon,", "evening, night"])]):
    cls("e" + n, i, tE, n, vals, stereo="«enumeration»", fill="#FFF8E7")

b = B
# User ◆— PrivacySettings
y = b["priv"]["cy"]; line(ax, [(b["user"]["l"], y), (b["priv"]["r"], y)], head=None, tail="diamond")
m(b["user"]["l"] - 0.2, y + 0.15, "1"); m(b["priv"]["r"] + 0.15, y + 0.15, "1")
# User — HouseholdProfile (gutter x=4.5)
yu = b["user"]["b"] + 0.75
line(ax, [(b["user"]["l"], yu), (4.5, yu), (4.5, b["prof"]["t"] - 0.4), (b["prof"]["r"], b["prof"]["t"] - 0.4)], head=None, tail="diamond")
m(b["user"]["l"] - 0.2, yu + 0.15, "1"); m(b["prof"]["r"] + 0.25, b["prof"]["t"] - 0.25, "0..1")
# User — HomeHours (gutter x=4.8)
yh = b["user"]["b"] + 0.3; yhh = b["hh"]["t"] - 0.3
line(ax, [(b["user"]["l"], yh), (4.8, yh), (4.8, yhh), (b["hh"]["r"], yhh)], head=None, tail="diamond")
m(b["user"]["l"] - 0.2, yh + 0.15, "1"); m(b["hh"]["r"] + 0.15, yhh + 0.15, "1")
# User ◆— UserHabit
x = b["user"]["cx"]; line(ax, [(x, b["user"]["b"]), (x, b["uh"]["t"])], head=None, tail="diamond")
m(x + 0.15, b["user"]["b"] - 0.35, "1"); m(x + 0.25, b["uh"]["t"] + 0.15, "0..*")
# User — Recommendation
xs = b["user"]["r"] - 0.5; yr = b["uh"]["t"] + 0.45
line(ax, [(xs, b["user"]["b"]), (xs, yr), (b["rec"]["cx"], yr), (b["rec"]["cx"], b["rec"]["t"])], head="vee",
     label="receives", lpos=((xs + b["rec"]["cx"]) / 2 + 0.3, yr + 0.15), bbox=None)
m(xs + 0.15, b["user"]["b"] - 0.2, "1", ha="left"); m(b["rec"]["cx"] + 0.3, b["rec"]["t"] + 0.15, "0..*")
# User — WG (+ association class)
yw = b["wg"]["t"] - 0.9
line(ax, [(b["user"]["r"], yw), (b["wg"]["l"], yw)], head=None, label="member of", lpos=((b["user"]["r"] + b["wg"]["l"]) / 2, yw - 0.18), bbox=None)
m(b["user"]["r"] + 0.25, yw + 0.15, "1..*"); m(b["wg"]["l"] - 0.25, yw + 0.15, "0..1")
line(ax, [(b["wgm"]["cx"], b["wgm"]["b"]), (b["wgm"]["cx"], yw)], head=None, dashed=True)
# WG ◆— WGAgreement / WGChallenge
x = b["wg"]["cx"]; line(ax, [(x, b["wg"]["b"]), (x, b["agr"]["t"])], head=None, tail="diamond")
m(x + 0.15, b["wg"]["b"] - 0.35, "1"); m(x + 0.25, b["agr"]["t"] + 0.15, "0..1")
xr = W - 0.3; yc = b["chal"]["t"] - 0.35
line(ax, [(b["wg"]["r"], b["wg"]["cy"]), (xr, b["wg"]["cy"]), (xr, yc), (b["chal"]["r"], yc)], head=None, tail="diamond")
m(b["wg"]["r"] + 0.15, b["wg"]["cy"] + 0.15, "1"); m(b["chal"]["r"] + 0.25, yc + 0.15, "0..*")
# HouseholdProfile — UserType
x = b["prof"]["cx"]; line(ax, [(x, b["prof"]["b"]), (x, b["type"]["t"])], head="vee", label="classified as", lpos=(x + 0.75, (b["prof"]["b"] + b["type"]["t"]) / 2), bbox=None)
m(x - 0.2, b["prof"]["b"] - 0.15, "*"); m(x - 0.2, b["type"]["t"] + 0.15, "1")
# UserHabit ◆— CheckIn
x = b["uh"]["cx"]; line(ax, [(x, b["uh"]["b"]), (x, b["ci"]["t"])], head=None, tail="diamond")
m(x + 0.15, b["uh"]["b"] - 0.35, "1"); m(x + 0.25, b["ci"]["t"] + 0.15, "0..*")
# UserHabit — Habit
yh2 = b["uh"]["b"] + 0.35; yh3 = b["habit"]["t"] - 0.35
line(ax, [(b["uh"]["r"], yh2), (9.28, yh2), (9.28, yh3), (b["habit"]["l"], yh3)], head="vee", label="tracks", lpos=(9.28, (yh2 + yh3) / 2), rotation=90)
m(b["uh"]["r"] + 0.15, yh2 + 0.15, "*"); m(b["habit"]["l"] - 0.15, yh3 + 0.15, "1")
# Recommendation — Habit
x = b["rec"]["cx"]; line(ax, [(x, b["rec"]["b"]), (x, b["habit"]["t"])], head="vee", label="recommends", lpos=(x + 0.7, (b["rec"]["b"] + b["habit"]["t"]) / 2), bbox=None)
m(x - 0.2, b["rec"]["b"] - 0.15, "*"); m(x - 0.2, b["habit"]["t"] + 0.15, "1")
# Recommendation ◆— Reason (gutter x=13.88)
yr2 = b["rec"]["b"] + 0.35; yr3 = b["reason"]["t"] - 0.35
line(ax, [(b["rec"]["r"], yr2), (13.88, yr2), (13.88, yr3), (b["reason"]["l"], yr3)], head=None, tail="diamond")
m(b["rec"]["r"] + 0.12, yr2 + 0.15, "1", ha="left"); m(b["reason"]["l"] - 0.3, yr3 + 0.15, "1..*")
# Habit — Habit (pairs with, from association rules)
hb = b["habit"]; x1, x2 = hb["l"] + 1.0, hb["r"] - 1.0; yl = hb["b"] - 0.45
line(ax, [(x1, hb["b"]), (x1, yl), (x2, yl), (x2, hb["b"])], head=None, label="pairs with  (association rules)", lpos=((x1 + x2) / 2, yl - 0.17), bbox=None)
m(x1 - 0.25, hb["b"] - 0.15, "0..*"); m(x2 + 0.25, hb["b"] - 0.15, "0..*")
# dependencies into GreenWindow
yg = b["gw"]["t"] - 0.75
line(ax, [(b["hh"]["r"], yg), (b["gw"]["l"], yg)], head="vee", dashed=True, label="«use»", lpos=((b["hh"]["r"] + b["gw"]["l"]) / 2, yg + 0.17), bbox=None)
line(ax, [(b["grid"]["l"], yg), (b["gw"]["r"], yg)], head="vee", dashed=True, label="«use»", lpos=((b["grid"]["l"] + b["gw"]["r"]) / 2, yg + 0.17), bbox=None)
save(fig, "class_diagram")
