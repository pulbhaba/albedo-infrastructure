#!/usr/bin/env python3
"""Write the browser runtime configuration served with the frontend."""

import json
import os
import sys
from pathlib import Path


def build_config() -> dict[str, str]:
    return {
        "authApiUrl": os.environ.get("VUE_AUTH_API_URL", ""),
        "novelsApiUrl": os.environ.get("VUE_NOVELS_API_URL", ""),
        "clientId": os.environ.get("VUE_APP_CLIENT_ID", "albedo-client"),
        "clientSecret": os.environ.get("VUE_APP_CLIENT_SECRET", ""),
    }


def main() -> None:
    payload = json.dumps(build_config(), sort_keys=True)
    output = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/config.js")
    output.write_text(
        f"window.__ALBEDO_CONFIG__ = {payload};\n",
        encoding="utf-8",
    )


if __name__ == "__main__":
    main()
