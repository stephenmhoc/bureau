#!/usr/bin/env python3
"""Registers Bureau for Mac's App IDs and makes their Developer ID profiles with the App Store Connect API.

  scripts/release-mac.sh profiles     the way to run it; it finds the certificate and the API key

Usage: mac-profiles.py list | make <SHA-1 of the Developer ID certificate> <folder>
Reads ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH. Never prints the key or a token.
"""
import base64, hashlib, json, os, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

API = "https://api.appstoreconnect.apple.com/v1/"
APPS = [("com.merimerimeri.bureau.mac", "Bureau for Mac", "Bureau Mac Developer ID", "Bureau_Mac"),
        ("com.merimerimeri.bureau.cli", "Bureau CLI", "Bureau CLI Developer ID", "Bureau_CLI")]


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=")


def token():
    now = int(time.time())
    head = {"alg": "ES256", "kid": os.environ["ASC_KEY_ID"], "typ": "JWT"}
    body = {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}
    signing = b".".join(b64(json.dumps(p).encode()) for p in (head, body))
    der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", os.environ["ASC_KEY_PATH"]],
                         input=signing, capture_output=True, check=True).stdout
    # DER SEQUENCE { INTEGER r, INTEGER s } to the 64 raw bytes a JWT carries.
    raw, at = b"", 2
    for _ in range(2):
        size = der[at + 1]
        raw += int.from_bytes(der[at + 2:at + 2 + size], "big").to_bytes(32, "big")
        at += 2 + size
    return (signing + b"." + b64(raw)).decode()


def call(method, path, body=None):
    request = urllib.request.Request(API + path, method=method, data=json.dumps(body).encode() if body else None,
                                     headers={"Authorization": "Bearer " + TOKEN, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            text = response.read()
            return json.loads(text) if text else {}
    except urllib.error.HTTPError as error:
        try:
            why = "; ".join(e.get("detail") or e["title"] for e in json.load(error)["errors"])
        except Exception:
            why = str(error)
        sys.exit(f"Apple refused {method} {path.split('?')[0]}: {why}")


def certificates():
    found = call("GET", "certificates?limit=200")["data"]
    return [c for c in found if c["attributes"]["certificateType"].startswith("DEVELOPER_ID_APPLICATION")]


def sha1(certificate):
    return hashlib.sha1(base64.b64decode(certificate["attributes"]["certificateContent"])).hexdigest().upper()


def bundle_id(identifier):
    # The filter also matches longer identifiers.
    query = urllib.parse.urlencode({"filter[identifier]": identifier, "limit": 200})
    return next((b for b in call("GET", "bundleIds?" + query)["data"]
                 if b["attributes"]["identifier"] == identifier), None)


def make(fingerprint, folder):
    certificate = next((c for c in certificates() if sha1(c) == fingerprint.upper()), None)
    if not certificate:
        sys.exit("the Developer ID certificate in the Keychain isn't one of this team's")
    os.makedirs(folder, exist_ok=True)
    for identifier, title, name, file in APPS:
        path = os.path.join(folder, file + ".provisionprofile")
        if os.path.exists(path):
            print(f"kept {path}")
            continue
        bundle = bundle_id(identifier)
        if not bundle:
            bundle = call("POST", "bundleIds", {"data": {"type": "bundleIds", "attributes": {
                "identifier": identifier, "name": title, "platform": "MAC_OS"}}})["data"]
            print(f"registered {identifier}")
        # A dated name: Apple refuses a second profile with the same one, and this never deletes the old.
        profile = call("POST", "profiles", {"data": {
            "type": "profiles",
            "attributes": {"name": f"{name} {time.strftime('%Y-%m-%d %H%M%S')}", "profileType": "MAC_APP_DIRECT"},
            "relationships": {
                "bundleId": {"data": {"type": "bundleIds", "id": bundle["id"]}},
                "certificates": {"data": [{"type": "certificates", "id": certificate["id"]}]}}}})["data"]
        with open(path, "wb") as out:
            out.write(base64.b64decode(profile["attributes"]["profileContent"]))
        print(f"made {path}")


TOKEN = token()
if sys.argv[1:] == ["list"]:
    for c in certificates():
        print(c["attributes"]["certificateType"], "expires", c["attributes"]["expirationDate"][:10], sha1(c)[:8])
    for identifier, *_ in APPS:
        print(identifier, "registered" if bundle_id(identifier) else "not registered")
elif len(sys.argv) == 4 and sys.argv[1] == "make":
    make(sys.argv[2], sys.argv[3])
else:
    sys.exit(__doc__)
