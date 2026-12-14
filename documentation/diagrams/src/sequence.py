from common import *
from matplotlib.patches import Rectangle
W, H = 17.0, 17.4
fig, ax = setup(W, H, "Sequence diagram – questionnaire → personal plan → start habit → green-hour reminder")
P = {"stu": (1.3, "Student"), "app": (4.7, "iOS app"), "api": (8.4, "Backend API"), "db": (12.0, "PostgreSQL"), "r": (15.3, "R analytics batch")}
X = {k: v[0] for k, v in P.items()}
top, bot = H - 0.95, 0.2
for k, (x, n) in P.items():
    if k == "stu": actor(ax, x, top - 0.05, n)
    else: box(ax, x, top, 2.3, 0.5, ":" + n, fc=MINT, ec=INK, size=10, r=0.05, weight="bold")
    ax.plot([x, x], [top - 0.7 if k != "stu" else top - 0.85, bot], color=SOFT, lw=1, ls=(0, (4, 3)), zorder=1)
y = top - 1.1; DY = 0.48; Ys = {}
def step(n=1): 
    global y; y -= DY * n
def msg(a, b, s, ret=False, tag=None):
    xa, xb = X[a], X[b]; sgn = 1 if xb > xa else -1
    off = 0.09
    line(ax, [(xa + sgn * off, y), (xb - sgn * off, y)], head="vee" if ret else "filled", dashed=ret, lw=1.1)
    text(ax, (xa + xb) / 2, y + 0.13, s, 8.5)
    if tag: Ys[tag] = y
    step()
def self_msg(a, s, tag=None):
    x = X[a] + 0.09
    line(ax, [(x, y + 0.1), (x + 0.45, y + 0.1), (x + 0.45, y - 0.18), (x + 0.03, y - 0.18)], head="filled", lw=1.1)
    text(ax, x + 0.55, y - 0.04, s, 8.5, ha="left")
    if tag: Ys[tag] = y
    step(1.15)
def frame(x0, x1, y0, y1, kind, guard=None):
    ax.add_patch(Rectangle((x0, y1), x1 - x0, y0 - y1, fc="none", ec=INK, lw=1.2, zorder=2))
    w = 0.25 + 0.085 * len(kind)
    ax.add_patch(plt.Polygon([(x0, y0), (x0 + w, y0), (x0 + w, y0 - 0.2), (x0 + w - 0.1, y0 - 0.3), (x0, y0 - 0.3)], fc=MINT, ec=INK, lw=1.2, zorder=3))
    text(ax, x0 + 0.08, y0 - 0.15, kind, 8.5, ha="left", weight="bold")
    if guard and kind == "alt": text(ax, x0 + 0.1, y0 - 0.48, guard, 8.5, ha="left", style="italic")
    elif guard: text(ax, x0 + w + 0.12, y0 - 0.15, guard, 8.5, ha="left", style="italic")
def act(k, y0, y1, dx=0):
    ax.add_patch(Rectangle((X[k] - 0.08 + dx, y1), 0.16, y0 - y1, fc="white", ec=INK, lw=1, zorder=2))

# 0. nightly batch, before the user arrives
f0 = y + 0.35; step(0.85)
msg("r", "db", "write centroids, habit ranking per type,\ntomorrow's CO₂ forecast", tag="r1"); act("r", Ys["r1"] + 0.15, Ys["r1"] - 0.1)
frame(X["db"] - 0.9, W - 0.2, f0, y + 0.15, "ref", "nightly batch (earlier, in the cleanest hour)")
step(0.5)
# 1. questionnaire -> plan
msg("stu", "app", "answer questionnaire O1–O6", tag="a0")
self_msg("app", "keep home hours on the phone")
msg("app", "api", "PUT /me/profile (answers)", tag="p0")
msg("api", "db", "save profile (postcode → region)", tag="d1")
msg("db", "api", "ok", ret=True, tag="d1e")
msg("api", "db", "read k-means centroids", tag="d2")
msg("db", "api", "centroids", ret=True, tag="d2e")
self_msg("api", "nearest centroid → user type")
msg("api", "db", "read habit ranking for user type", tag="d3")
msg("db", "api", "ranked habits + reasons", ret=True, tag="d3e")
msg("api", "app", "200 plan (user type, CO₂ estimate, first 3 habits)", ret=True, tag="p1")
msg("app", "stu", "show “Your plan” (O7)", ret=True, tag="a1")
step(0.4)
# 2. start a habit
msg("stu", "app", "tap “Start habit” on H07", tag="a2")
msg("app", "api", "POST /me/plan/habits/H07/start", tag="s0")
msg("api", "db", "insert user_habit (status = active)", tag="d4")
msg("db", "api", "ok", ret=True, tag="d4e")
msg("api", "app", "200 OK", ret=True, tag="s1")
step(0.4)
# 3. green hours
msg("app", "api", "GET /grid/intensity?date=tomorrow  (If-None-Match)", tag="g0")
altTop = y + 0.32; step(0.35)
msg("api", "db", "read cached forecast", tag="d5")
msg("db", "api", "24 hourly g CO₂/kWh values", ret=True, tag="d5e")
msg("api", "app", "200 forecast  (or 304 Not Modified)", ret=True, tag="g1")
ysplit = y + 0.2; step(0.3)
msg("api", "app", "503 Service Unavailable + Retry-After", ret=True, tag="g2")
self_msg("app", "reuse last forecast, retry later")
frame(X["app"] - 1.5, X["db"] + 0.9, altTop, y + 0.2, "alt", "[forecast ready]")
ax.plot([X["app"] - 1.5, X["db"] + 0.9], [ysplit, ysplit], color=INK, lw=1, ls=(0, (5, 3)))
text(ax, X["app"] - 1.4, ysplit - 0.18, "[not ready yet]", 8.5, ha="left", style="italic")
step(0.4)
self_msg("app", "green window = forecast ∩ home hours", tag="w0")
self_msg("app", "schedule local notification")
msg("app", "stu", "reminder: “Greenest window today 12–15 h”", ret=False, tag="a3")
# activation bars
act("app", Ys["a0"] + 0.05, Ys["a1"] - 0.05)
act("api", Ys["p0"] + 0.05, Ys["p1"] - 0.05)
for a, b in [("d1", "d1e"), ("d2", "d2e"), ("d3", "d3e"), ("d4", "d4e"), ("d5", "d5e")]: act("db", Ys[a] + 0.05, Ys[b] - 0.05)
act("app", Ys["a2"] + 0.05, Ys["s1"] - 0.05); act("api", Ys["s0"] + 0.05, Ys["s1"] - 0.05)
act("app", Ys["g0"] + 0.05, Ys["a3"] - 0.05); act("api", Ys["g0"] + 0.05, Ys["g2"] - 0.05)
print("bottom y", y)
save(fig, "sequence_diagram")
