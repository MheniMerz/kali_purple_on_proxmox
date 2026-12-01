"""Create local OpenCTI credentials without printing them."""

import base64
import json
import os
import secrets
import sys
import uuid
from pathlib import Path

path = Path(sys.argv[1])
settings = {
    "admin_token": str(uuid.uuid4()),
    "admin_password": secrets.token_urlsafe(36),
    "encryption_key": base64.b64encode(secrets.token_bytes(32)).decode(),
    "health_key": secrets.token_hex(32),
    "storage_password": secrets.token_urlsafe(36),
    "queue_password": secrets.token_urlsafe(36),
}
with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as output:
    json.dump(settings, output)
    output.write("\n")
