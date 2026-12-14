"""Small drawing helpers for the UML diagrams (matplotlib only, 1 unit = 1 inch)."""
import math, os
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch, Ellipse, Polygon, Rectangle, Circle

INK, GREEN, FILL, MINT, SOFT = "#1B4332", "#40916C", "#F1FAF4", "#95D5B2", "#4F6F62"
plt.rcParams["font.family"] = "DejaVu Sans"
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")

def setup(W, H, title=None):
    fig = plt.figure(figsize=(W, H))
    ax = fig.add_axes([0, 0, 1, 1]); ax.set_xlim(0, W); ax.set_ylim(0, H); ax.axis("off")
    if title: ax.text(W / 2, H - 0.35, title, ha="center", va="center", fontsize=15, weight="bold", color=INK)
    return fig, ax

def save(fig, name):
    fig.savefig(os.path.join(OUT, name + ".png"), dpi=200, facecolor="white")
    fig.savefig(os.path.join(OUT, name + ".svg"), facecolor="white")
    plt.close(fig)

def text(ax, x, y, s, size=9.5, **kw):
    kw.setdefault("ha", "center"); kw.setdefault("va", "center"); kw.setdefault("color", INK)
    ax.text(x, y, s, fontsize=size, zorder=6, **kw)

def box(ax, x, y, w, h, s, fc=FILL, ec=GREEN, size=9.5, r=0.12, lw=1.3, **kw):
    ax.add_patch(FancyBboxPatch((x - w / 2, y - h / 2), w, h, boxstyle=f"round,pad=0,rounding_size={r}",
                                fc=fc, ec=ec, lw=lw, zorder=4))
    if s: text(ax, x, y, s, size, **kw)

def ellipse(ax, x, y, w, h, s, size=9.5):
    ax.add_patch(Ellipse((x, y), w, h, fc=FILL, ec=GREEN, lw=1.3, zorder=4)); text(ax, x, y, s, size)

def diamond(ax, x, y, s=0.22, label=None):
    ax.add_patch(Polygon([(x, y + s), (x + s, y), (x, y - s), (x - s, y)], fc="white", ec=INK, lw=1.3, zorder=4))
    if label: text(ax, x + s + 0.08, y + s * 0.9, label, 8.5, ha="left", style="italic")

def actor(ax, x, y, label, size=9.5):
    k = dict(color=INK, lw=1.6, zorder=5)
    ax.add_patch(Circle((x, y + 0.42), 0.13, fill=False, ec=INK, lw=1.6, zorder=5))
    ax.plot([x, x], [y + 0.29, y - 0.05], **k); ax.plot([x - 0.25, x + 0.25], [y + 0.18, y + 0.18], **k)
    ax.plot([x, x - 0.2], [y - 0.05, y - 0.38], **k); ax.plot([x, x + 0.2], [y - 0.05, y - 0.38], **k)
    text(ax, x, y - 0.6, label, size)

def _head(ax, p, q, kind, color, size=0.13):
    (x1, y1), (x2, y2) = p, q
    a = math.atan2(y2 - y1, x2 - x1); ux, uy = math.cos(a), math.sin(a); px, py = -uy, ux
    if kind in ("vee", "filled", "triangle"):
        w = size * 0.55
        pts = [(x2, y2), (x2 - ux * size + px * w, y2 - uy * size + py * w), (x2 - ux * size - px * w, y2 - uy * size - py * w)]
        if kind == "vee":
            ax.plot([pts[1][0], x2, pts[2][0]], [pts[1][1], y2, pts[2][1]], color=color, lw=1.3, zorder=5)
        else:
            ax.add_patch(Polygon(pts, closed=True, fc=color if kind == "filled" else "white", ec=color, lw=1.3, zorder=5))
    elif kind in ("diamond", "odiamond"):
        L, w = size * 1.6, size * 0.5
        pts = [(x2, y2), (x2 - ux * L / 2 + px * w, y2 - uy * L / 2 + py * w), (x2 - ux * L, y2 - uy * L),
               (x2 - ux * L / 2 - px * w, y2 - uy * L / 2 - py * w)]
        ax.add_patch(Polygon(pts, closed=True, fc=color if kind == "diamond" else "white", ec=color, lw=1.3, zorder=5))

def line(ax, pts, head="vee", tail=None, dashed=False, color=INK, label=None, lpos=None, lsize=8.5, lw=1.2, **lkw):
    xs, ys = zip(*pts)
    ax.plot(xs, ys, color=color, lw=lw, ls=(0, (5, 3)) if dashed else "-", zorder=3, solid_capstyle="butt")
    if head: _head(ax, pts[-2], pts[-1], head, color)
    if tail: _head(ax, pts[1], pts[0], tail, color)
    if label:
        if lpos is None:
            i = len(pts) // 2 - 1 if len(pts) > 2 else 0
            lpos = ((pts[i][0] + pts[i + 1][0]) / 2, (pts[i][1] + pts[i + 1][1]) / 2)
        lkw.setdefault("bbox", dict(fc="white", ec="none", pad=1.0))
        text(ax, lpos[0], lpos[1], label, lsize, **lkw)
