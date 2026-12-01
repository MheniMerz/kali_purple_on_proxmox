#!/usr/bin/env python3
"""Import the synthetic STIX bundle and verify its searchable objects in OpenCTI."""

import argparse
import json
from pathlib import Path
import time

from pycti import OpenCTIApiClient
from stix2 import parse

ENDPOINT = "http://127.0.0.1:8480"


def verify(credentials_path):
    bundle_path = Path(__file__).with_name("violet-fixture.json")
    bundle = parse(bundle_path.read_text(encoding="utf-8"))
    fixture = {obj.type: obj for obj in bundle.objects}
    credentials = json.loads(credentials_path.read_text(encoding="utf-8"))
    client = OpenCTIApiClient(ENDPOINT, credentials["admin_token"], log_level="error")
    _, oversized_objects = client.stix2.import_bundle_from_file(str(bundle_path))
    if oversized_objects:
        raise SystemExit("OpenCTI rejected objects from the synthetic bundle.")

    indicator = fixture["indicator"]
    family = fixture["malware"]
    relationship = fixture["relationship"]
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        indicators = client.indicator.list(
            search=indicator.name, customAttributes="id name pattern"
        )
        families = client.malware.list(search=family.name, customAttributes="id name")
        matching_indicators = [
            item for item in indicators
            if item["name"] == indicator.name and item["pattern"] == indicator.pattern
        ]
        matching_families = [item for item in families if item["name"] == family.name]
        if len(matching_indicators) == 1 and len(matching_families) == 1:
            links = client.stix_core_relationship.list(
                fromId=[matching_indicators[0]["id"]],
                toId=[matching_families[0]["id"]],
                relationship_type=[relationship.relationship_type],
                customAttributes="id relationship_type",
            )
            if len(links) == 1 and links[0]["relationship_type"] == relationship.relationship_type:
                print(f"Search found {indicator.name} ({matching_indicators[0]['id']}).")
                print(f"Search found its indicates relationship to {family.name} ({links[0]['id']}).")
                return
        time.sleep(2)
    raise SystemExit("The indicator, family, and one matching relationship did not become searchable.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--credentials", type=Path, required=True)
    verify(parser.parse_args().credentials)


if __name__ == "__main__":
    main()
