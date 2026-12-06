"""Command-line entry point for the scheduler (section 6.1).

    python -m app.jobs grid      # after R's daily forecast (~17:30 Europe/Berlin)
    python -m app.jobs nightly   # 02:00 Europe/Berlin, or the cleanest hour R forecasts

It uses the same store and R service settings as the API (HEC_STORE, HEC_R_SERVICE_URL).
With the in-memory store this is only useful for a smoke test; use the internal
HTTP endpoints (POST /internal/jobs/...) against a running API instead.
"""

import json
import sys

from .config import Settings
from .deps import Context
from .r_client import HttpRAnalytics
from .repository import make_repository
from .services import jobs


def main(argv: list[str]) -> int:
    if len(argv) != 1 or argv[0] not in ("grid", "nightly"):
        print(__doc__)
        return 2
    settings = Settings()
    ctx = Context(settings=settings, repo=make_repository(settings.store),
                  r=HttpRAnalytics(settings.r_service_url, settings.r_timeout_s))
    result = jobs.refresh_grid(ctx) if argv[0] == "grid" else jobs.nightly(ctx)
    print(json.dumps(result, indent=2, default=str))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
