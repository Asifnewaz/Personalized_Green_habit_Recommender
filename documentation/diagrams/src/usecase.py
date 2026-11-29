from common import *
from matplotlib.patches import FancyBboxPatch
W, H = 15.5, 14.2
fig, ax = setup(W, H, "Use case diagram – Home Energy Coach")
# system boundary
ax.add_patch(FancyBboxPatch((3.2, 0.4), 8.6, 13.0, boxstyle="round,pad=0,rounding_size=0.25", fc="#FBFEFC", ec=GREEN, lw=2, zorder=1))
text(ax, 7.5, 13.15, "Home Energy Coach (iOS app + backend)", 11.5, weight="bold")
A, B = 5.4, 9.6        # use-case columns
EW, EH = 3.0, 0.62
y0, dy = 12.45, 0.78
rows = {}
colA = ["Create account", "Log in", "Complete home\nquestionnaire (O1–O6)", "View dashboard", "View Green Hours\nforecast",
        "Start or dismiss\na habit", "Check in a habit", "Receive green-hour\nreminder", "Tick off quick wins",
        "View impact\n(CO₂ saved, habits formed)", "Manage privacy & data", "View app's own\ngreen-software footprint"]
for i, s in enumerate(colA):
    y = y0 - i * dy; rows[s] = (A, y); ellipse(ax, A, y, EW, EH, s, 9)
def uc(s, x, y): rows[s] = (x, y); ellipse(ax, x, y, EW, EH, s, 9)
# column B: extensions / inclusions next to their base use case
uc("Join WG with\ninvite code", B, rows["Create account"][1])
uc("Log in with Face ID", B, rows["Log in"][1])
uc("Get personalised plan\n(user type, first habits)", B, rows["Complete home\nquestionnaire (O1–O6)"][1])
uc("See why a habit is\nrecommended", B, rows["Start or dismiss\na habit"][1])
uc("Export my data", B, rows["Manage privacy & data"][1] + 0.39)
uc("Delete my account", B, rows["Manage privacy & data"][1] - 0.39)
# WG use cases (column A, bottom) and system use cases (column B, bottom)
yW = y0 - 12 * dy - 0.35
for i, s in enumerate(["Create WG /\nrotate invite code", "Sign WG agreement", "Follow WG challenge"]):
    uc(s, A, yW - i * dy)
for i, s in enumerate(["Ingest SMARD grid data", "Forecast tomorrow's\ngrid CO₂", "Run nightly analysis\n(user types, ranking,\nhabit strength)"]):
    uc(s, B, yW + 0.2 - i * 1.0)

# actors
sx, sy = 1.4, 8.4; actor(ax, sx, sy, "Student / renter")
wx, wy = 1.4, yW - dy; actor(ax, wx, wy, "WG member")
line(ax, [(wx, wy + 0.72), (sx, sy - 0.85)], head="triangle", label="generalisation", lpos=(wx + 0.05, (wy + sy) / 2), lsize=8, rotation=90)
for s in colA:
    x, y = rows[s]; line(ax, [(sx + 0.35, sy + 0.15), (x - EW / 2 + 0.02, y)], head=None, lw=1.0)
for s in ["Create WG /\nrotate invite code", "Sign WG agreement", "Follow WG challenge"]:
    x, y = rows[s]; line(ax, [(wx + 0.35, wy + 0.15), (x - EW / 2 + 0.02, y)], head=None, lw=1.0)
# right-hand actors
schx, schy = 13.9, yW - 0.4; actor(ax, schx, schy, "Scheduler «timer»")
box(ax, 13.9, yW + 1.55, 2.4, 0.8, "«external system»\nSMARD (Bundesnetzagentur)", fc="white", ec=INK, size=8.5)
box(ax, 13.9, yW - 2.35, 2.4, 0.62, "«system»\nR analytics batch", fc="white", ec=INK, size=8.5)
def assoc(s, pt):
    x, y = rows[s]; line(ax, [(x + EW / 2 - 0.02, y), pt], head=None, lw=1.0)
assoc("Ingest SMARD grid data", (12.7, yW + 1.4))
assoc("Ingest SMARD grid data", (schx - 0.35, schy + 0.2))
assoc("Run nightly analysis\n(user types, ranking,\nhabit strength)", (schx - 0.35, schy + 0.05))
assoc("Forecast tomorrow's\ngrid CO₂", (12.7, yW - 2.25))
assoc("Run nightly analysis\n(user types, ranking,\nhabit strength)", (12.7, yW - 2.4))

# include / extend
def dep(frm, to, kind):
    (x1, y1), (x2, y2) = rows[frm], rows[to]
    if abs(y1 - y2) < 0.05:     # horizontal, B -> A or A -> B
        if x1 > x2: p, q = (x1 - EW / 2, y1), (x2 + EW / 2, y2)
        else:       p, q = (x1 + EW / 2, y1), (x2 - EW / 2, y2)
    elif x1 == x2:              # vertical
        p, q = ((x1, y1 - EH / 2), (x2, y2 + EH / 2)) if y1 > y2 else ((x1, y1 + EH / 2), (x2, y2 - EH / 2))
    else:
        p, q = (x1 - EW / 2 + 0.05, y1), (x2 + EW / 2 - 0.05, y2 + (0.12 if y1 > y2 else -0.12))
    if x1 == x2: line(ax, [p, q], head="vee", dashed=True, label=kind, lsize=8, lpos=(x1 + 0.5, (p[1] + q[1]) / 2), bbox=None)
    else: line(ax, [p, q], head="vee", dashed=True, label=kind, lsize=8)
dep("Join WG with\ninvite code", "Create account", "«extend»")
dep("Log in with Face ID", "Log in", "«extend»")
dep("Complete home\nquestionnaire (O1–O6)", "Get personalised plan\n(user type, first habits)", "«include»")
dep("See why a habit is\nrecommended", "Start or dismiss\na habit", "«extend»")
dep("Export my data", "Manage privacy & data", "«extend»")
dep("Delete my account", "Manage privacy & data", "«extend»")
dep("Ingest SMARD grid data", "Forecast tomorrow's\ngrid CO₂", "«include»")
save(fig, "use_case_diagram")
