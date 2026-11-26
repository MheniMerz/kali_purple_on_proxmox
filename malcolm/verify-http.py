#!/usr/bin/env python3
"""Verify the lab HTTP conversations and exported packet data in Arkime."""

import argparse
import base64
import json
import pathlib
import re
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request

PCAP_MAGIC = {bytes.fromhex(value) for value in ("a1b2c3d4", "d4c3b2a1", "a1b23c4d", "4d3cb2a1")}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def verify(args):
    credentials = f"{args.user}:{args.password_file.read_text().strip()}".encode()
    auth = "Basic " + base64.b64encode(credentials).decode()
    opener = urllib.request.build_opener(
        urllib.request.ProxyHandler({}),
        urllib.request.HTTPSHandler(context=ssl.create_default_context(cafile=args.ca)),
        NoRedirect(),
    )
    paths = {kind: f"/kali-purple-{kind}?run={args.run_id}" for kind in ("control", "positive")}

    def query(endpoint, expression):
        params = urllib.parse.urlencode({"date": "-1", "expression": expression})
        request = urllib.request.Request(
            f"{args.endpoint.rstrip('/')}/arkime/api/sessions{endpoint}?{params}",
            headers={"Authorization": auth},
        )
        with opener.open(request, timeout=15) as response:
            return response.read(1024 * 1024)

    for kind, path in paths.items():
        expression = f'http.uri == "*{path}"'
        deadline = time.monotonic() + args.timeout
        while True:
            try:
                sessions = json.loads(query("", expression))
                if sessions.get("bsqErr") or sessions.get("error"):
                    raise SystemExit(f"Arkime rejected the {kind} search expression.")
                if sessions.get("data"):
                    pcap = query("/pcap", expression)
                    request = f"GET {path} HTTP/1.".encode()
                    if pcap[:4] in PCAP_MAGIC and request in pcap and b"Kali Purple HTTP fixture\n" in pcap:
                        nodes = ", ".join(sorted({entry["node"] for entry in sessions["data"] if entry.get("node")}))
                        print(f"{kind}: indexed on {nodes} and exported {len(pcap)} bytes of matching HTTP packets")
                        break
            except urllib.error.HTTPError as error:
                if error.code not in (502, 503, 504):
                    raise SystemExit(f"Arkime returned HTTP {error.code} for the {kind} fixture.") from error
            except (TimeoutError, ConnectionRefusedError, urllib.error.URLError) as error:
                if isinstance(getattr(error, "reason", None), ssl.SSLCertVerificationError):
                    raise SystemExit("Arkime HTTPS certificate verification failed.") from error
            if time.monotonic() >= deadline:
                raise SystemExit(f"The {kind} HTTP fixture did not become searchable and exportable in Arkime.")
            time.sleep(5)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run_id")
    parser.add_argument("--endpoint", default="https://127.0.0.1:8444")
    parser.add_argument("--user", default="labadmin")
    parser.add_argument("--ca", required=True)
    parser.add_argument("--password-file", required=True, type=pathlib.Path)
    parser.add_argument("--timeout", type=int, default=240)
    args = parser.parse_args()
    endpoint = urllib.parse.urlsplit(args.endpoint)
    if endpoint.scheme != "https" or endpoint.hostname not in ("127.0.0.1", "localhost") or endpoint.username:
        parser.error("pass a trusted HTTPS endpoint through a local SSH forward")
    if not re.fullmatch(r"[a-z0-9]{24}", args.run_id) or args.timeout <= 0:
        parser.error("use a valid fixture run ID and a positive timeout")
    verify(args)


if __name__ == "__main__":
    main()
