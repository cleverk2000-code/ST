import os,sys,tempfile,unittest,threading
from pathlib import Path
from unittest.mock import patch
from http.server import BaseHTTPRequestHandler,HTTPServer
from urllib.parse import urlencode
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import oauth,manager,patch_cli_oauth,webapp

class OAuthTests(unittest.TestCase):
 def test_cli_adapter(self):
  src="import { writeFileSync } from 'node:fs';\napp.listen(port, async () => {\nawait open("+chr(96)+"http://localhost:"+chr(36)+"{port}/start"+chr(96)+");\n});"
  out=patch_cli_oauth.patch(src)
  self.assertIn("app.listen(port, '127.0.0.1'",out)
  self.assertIn("ST_MANAGER_LOGIN_FILE",out)
  self.assertNotIn("await open(",out)
  with self.assertRaises(ValueError):patch_cli_oauth.patch(out)
 def test_callback(self):
  p=61973
  self.assertEqual(oauth.callback_target(p,"http://localhost:61973/finish?code=Abc%2B%3D"),"http://127.0.0.1:61973/finish?code=Abc%2B%3D")
  for bad in ["https://localhost:61973/finish?code=a","http://localhost:61974/finish?code=a","http://example.com:61973/finish?code=a","http://localhost:61973/finish?code=a&code=b","http://localhost:61973/start?code=a","http://localhost:61973/finish?error=denied","http://localhost:61973/finish?code=a#fragment","http://localhost:61973@evil.invalid/finish?code=a"]:
   with self.assertRaises(ValueError):oauth.callback_target(p,bad)
 def test_loopback_handoff(self):
  seen=[]
  class H(BaseHTTPRequestHandler):
   def log_message(self,*a):pass
   def do_GET(self):
    if self.path=="/start":
     self.send_response(302)
     self.send_header("Location","https://oauthin-regional.api.smartthings.com/oauth/authorize?"+urlencode({"redirect_uri":"http://localhost:"+str(self.server.server_port)+"/finish","code_challenge_method":"S256","code_challenge":"abc"}))
     self.end_headers()
    else:
     seen.append(self.path);self.send_response(200);self.end_headers();self.wfile.write(b"ok")
  with HTTPServer(("127.0.0.1",0),H) as server:
   th=threading.Thread(target=server.serve_forever,daemon=True);th.start()
   try:
    p=server.server_port;link=oauth.authorize_link(p)
    self.assertTrue(link.startswith("https://oauthin-regional.api.smartthings.com/"))
    job=oauth.Login("/tmp/unused");job.port=p;job.link=link
    job.submit("http://localhost:"+str(p)+"/finish?code=xyz")
    self.assertEqual(seen,["/finish?code=xyz"])
    self.assertIsNone(job.view())
    with self.assertRaises(ValueError):job.submit("http://localhost:"+str(p)+"/finish?code=xyz")
   finally:server.shutdown();th.join()
 def test_auth_storage_and_fallback(self):
  with tempfile.TemporaryDirectory() as td,patch.object(manager,"DATA",Path(td)),patch.dict(os.environ,{"SMARTTHINGS_TOKEN":"not-for-oauth","SMARTTHINGS_PROFILE":"other"}):
   with self.assertRaises(ValueError):manager.CLI()
   env=oauth.auth_env(td,Path(td)/"logs")
   self.assertNotIn("SMARTTHINGS_TOKEN",env);self.assertNotIn("SMARTTHINGS_PROFILE",env)
   self.assertEqual((Path(td)/"oauth-cli").stat().st_mode & 0o777,0o700)
   (Path(td)/"oauth-cli"/"validated").touch()
   with patch.object(manager.subprocess,"run") as run:
    run.return_value.returncode=0;run.return_value.stdout="[]"
    self.assertEqual(manager.CLI().run(["edge:drivers"],True),[])
    cmd=run.call_args.args[0]
    self.assertNotIn("--token",cmd);self.assertEqual(run.call_args.kwargs["env"]["HOME"],env["HOME"])
    manager.CLI("test-token-123456").run(["edge:drivers"],True)
    self.assertIn("--token",run.call_args.args[0]);self.assertNotEqual(run.call_args.kwargs["env"]["HOME"],env["HOME"])
   oauth.forget(td);self.assertFalse(oauth.saved(td))
 def test_login_ui_and_owner(self):
  w=webapp
  with tempfile.TemporaryDirectory() as td,patch.object(manager,"DATA",Path(td)),patch.dict(os.environ,{"ST_TEST":"1"}),patch.dict(w.state,{"busy":False,"lines":[]}),patch.object(w,"login_job",None):
   c=w.app.test_client()
   self.assertIn("삼성 계정 OAuth",c.get("/").get_data(as_text=True))
   self.assertEqual(c.post("/",data={"action":"oauth_login","csrf":"bad"}).status_code,403)
   with patch.object(w.threading,"Thread"):
    self.assertEqual(c.post("/",data={"action":"oauth_login","csrf":w.csrf}).status_code,200)
   other=w.app.test_client()
   self.assertEqual(other.post("/",data={"action":"oauth_cancel","csrf":w.csrf}).status_code,403)
   self.assertEqual(c.post("/",data={"action":"oauth_cancel","csrf":w.csrf}).status_code,200)
   self.assertTrue(w.login_job[1].cancelled.is_set())

if __name__=="__main__":unittest.main()
