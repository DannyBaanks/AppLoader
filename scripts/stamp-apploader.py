"""Identify the unsigned payload even when iOS has replaced its signature."""
import hashlib
import plistlib
import shutil
import sys
from pathlib import Path

app = Path(sys.argv[1])
resources = Path(__file__).resolve().parents[1] / "Resources"
info = app / "Info.plist"
metadata = plistlib.loads(info.read_bytes())
assert metadata["CFBundleIdentifier"] == "dev.isyco.iloaderios"
assert (app / "PlugIns/LiveProcess.appex/LiveProcess").is_file()
assert "AppLoaderPayloadSHA256" not in metadata
for name in ("ISyCodeMovil-180.png", "ISyMusic-180.png", "ISyMusic-LICENSE.txt"):
    shutil.copyfile(resources / name, app / name)

digest = hashlib.sha256()
for path in sorted(app.rglob("*")):
    if path.is_file():
        digest.update(path.relative_to(app).as_posix().encode() + bytes(1))
        with path.open("rb") as stream:
            digest.update(hashlib.file_digest(stream, "sha256").digest())
metadata["AppLoaderPayloadSHA256"] = digest.hexdigest()
info.write_bytes(plistlib.dumps(metadata, fmt=plistlib.FMT_BINARY))
print("AppLoaderPayloadSHA256", digest.hexdigest())
