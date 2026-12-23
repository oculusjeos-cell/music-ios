"""Registers the app's bundle id through the App Store Connect API and tries to turn on MusicKit. Prints no secrets."""
import json, os, time, urllib.error, urllib.parse, urllib.request
import jwt

BUNDLE = os.environ["APP_BUNDLE_ID"]
now = int(time.time())
token = jwt.encode({"iss": os.environ["APP_STORE_CONNECT_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                   open(os.environ["KEY_PATH"]).read(), algorithm="ES256",
                   headers={"kid": os.environ["APP_STORE_CONNECT_KEY_IDENTIFIER"], "typ": "JWT"})


def call(method, path, body=None):
    request = urllib.request.Request("https://api.appstoreconnect.apple.com/v1/" + path, method=method,
                                     data=json.dumps(body).encode() if body else None,
                                     headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return response.status, json.loads(response.read() or b"{}")
    except urllib.error.HTTPError as error:
        data = json.loads(error.read() or b"{}")
        print(method, path.split("?")[0], error.code, "; ".join(f"{e.get('code')}: {e.get('detail')}" for e in data.get("errors", [])))
        return error.code, data


query = "bundleIds?" + urllib.parse.urlencode({"filter[identifier]": BUNDLE, "limit": 50})
found = [b for b in call("GET", query)[1].get("data", []) if b["attributes"]["identifier"] == BUNDLE]
if not found:
    status, made = call("POST", "bundleIds", {"data": {"type": "bundleIds", "attributes": {
        "identifier": BUNDLE, "name": "Playhead", "platform": "IOS"}}})
    found = [made["data"]] if status < 300 else []
print("bundle id registered:", bool(found))
if found:
    ident = found[0]["id"]
    for kind in ("MUSIC_KIT", "MUSICKIT"):
        status, _ = call("POST", "bundleIdCapabilities", {"data": {"type": "bundleIdCapabilities", "attributes": {"capabilityType": kind},
                         "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": ident}}}}})
        print(kind, status)
        if status < 300:
            break
    print("capabilities:", [c["attributes"]["capabilityType"] for c in call("GET", f"bundleIds/{ident}/bundleIdCapabilities")[1].get("data", [])])
