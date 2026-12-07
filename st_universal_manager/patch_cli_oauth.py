"""Narrow, fail-closed adapter for the pinned official SmartThings CLI.
The CLI still creates PKCE, exchanges the code and refreshes credentials.
Only its desktop browser launch is replaced with a local handoff file.
"""
import sys
from pathlib import Path

def patch(src):
    old="await open(\x60http://localhost:\x24{port}/start\x60)"
    new="""if (!process.env.ST_MANAGER_LOGIN_FILE) {
                console.error('Interactive Samsung login required in ST Universal Manager.')
                process.exit(78)
            }
            writeFileSync(process.env.ST_MANAGER_LOGIN_FILE, String(port), { mode: 0o600 })"""
    bind="app.listen(port, async () => {"
    if src.count(old)!=1 or src.count(bind)!=1 or "writeFileSync" not in src:
        raise ValueError("Unexpected pinned CLI OAuth implementation; refusing to patch")
    return src.replace(old,new).replace(bind,"app.listen(port, '127.0.0.1', async () => {")

if __name__=="__main__":
    p=Path(sys.argv[1])
    p.write_text(patch(p.read_text(encoding="utf-8")),encoding="utf-8")
