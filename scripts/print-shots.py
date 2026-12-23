"""Prints UI test screenshots as small base64 JPEGs between markers, named from the xcresult manifest."""
import base64, json, os, subprocess, sys

SIZE = os.environ.get("SHOT_SIZE", "640")
WIDTH = int(os.environ.get("SHOT_LINE", "3000"))

folder = sys.argv[1]
names = {}
try:
    for test in json.load(open(os.path.join(folder, "manifest.json"))):
        for a in test.get("attachments", []):
            names[a.get("exportedFileName")] = a.get("suggestedHumanReadableName", "")
except Exception as e:
    print("no manifest", e)
for file in sorted(os.listdir(folder)):
    if not file.endswith(".png"):
        continue
    src = os.path.join(folder, file)
    out = src + ".jpg"
    subprocess.run(["sips", "-Z", SIZE, "-s", "format", "jpeg", "-s", "formatOptions", "45", src, "--out", out],
                   capture_output=True)
    if not os.path.exists(out):
        continue
    data = base64.b64encode(open(out, "rb").read()).decode()
    print("SHOT-BEGIN " + (names.get(file) or file).split("_0_")[0])
    for i in range(0, len(data), WIDTH):
        print(data[i:i + WIDTH])
    print("SHOT-END")
