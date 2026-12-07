"""Local ingress handoff to official CLI's PKCE login; no custom token exchange."""
import json,os,re,shutil,subprocess,tempfile,threading,time
from pathlib import Path
from urllib.parse import urlsplit,parse_qs,urlencode
from urllib.request import Request,build_opener,HTTPRedirectHandler,ProxyHandler
from urllib.error import HTTPError

def auth_env(data,log_dir,login_file=None):
    root=Path(data)/"oauth-cli"
    root.mkdir(mode=0o700,parents=True,exist_ok=True);root.chmod(0o700)
    env={k:v for k,v in os.environ.items() if k not in ("SMARTTHINGS_TOKEN","SMARTTHINGS_PROFILE","ST_MANAGER_LOGIN_FILE")}
    for k,v in {"HOME":root,"XDG_DATA_HOME":root/"data","XDG_CONFIG_HOME":root/"config","XDG_CACHE_HOME":root/"cache","XDG_STATE_HOME":Path(log_dir)}.items():
        v.mkdir(mode=0o700,parents=True,exist_ok=True);env[k]=str(v)
    env.update(NO_COLOR="1",CI="true")
    if login_file is not None:env["ST_MANAGER_LOGIN_FILE"]=str(login_file)
    return env

def saved(data):
    # This marker means a previous read-only login probe succeeded, not that tokens cannot expire.
    return (Path(data)/"oauth-cli"/"validated").is_file()

def forget(data):
    p=Path(data)/"oauth-cli"
    if p.is_symlink():raise ValueError("Invalid auth directory")
    if p.exists():shutil.rmtree(p)

def authorize_link(port):
    if not 1024<=port<=65535:raise ValueError("Invalid local callback port")
    class NoRedirect(HTTPRedirectHandler):
        def redirect_request(self,*a):return None
    op=build_opener(ProxyHandler({}),NoRedirect())
    try:
        with op.open("http://127.0.0.1:"+str(port)+"/start",timeout=4):pass
    except HTTPError as e:
        if e.code not in (301,302,303,307,308):raise ValueError("OAuth redirect unavailable") from None
        link=e.headers.get("Location","")
        u=urlsplit(link);q=parse_qs(u.query)
        if u.scheme!="https" or u.netloc!="oauthin-regional.api.smartthings.com" or u.path!="/oauth/authorize" or u.fragment or q.get("redirect_uri")!=["http://localhost:"+str(port)+"/finish"] or q.get("code_challenge_method")!=["S256"] or not q.get("code_challenge"):
            raise ValueError("Unexpected Samsung OAuth redirect") from None
        return link
    raise ValueError("Missing Samsung OAuth redirect")

def callback_target(port,value):
    # User copies the failed phone-localhost redirect. Never request arbitrary URLs.
    u=urlsplit(value.strip())
    if u.scheme!="http" or u.netloc!="localhost:"+str(port) or u.path!="/finish" or u.fragment or len(value)>4096:
        raise ValueError("Paste the localhost callback URL from this login")
    q=parse_qs(u.query,keep_blank_values=True,strict_parsing=True)
    if set(q)!={"code"} or len(q["code"])!=1 or not re.fullmatch(r"[A-Za-z0-9._~+/=-]{1,2048}",q["code"][0]):
        raise ValueError("Invalid or denied login callback; start again")
    return "http://127.0.0.1:"+str(port)+"/finish?"+urlencode({"code":q["code"][0]})

class Login:
    def __init__(self,data):
        self.data=Path(data);self.lock=threading.Lock()
        self.port=None;self.link=None;self.submitted=False;self.cancelled=threading.Event()
    def view(self):
        with self.lock:return self.link if not self.submitted else None
    def cancel(self):self.cancelled.set()
    def submit(self,value):
        with self.lock:
            if self.cancelled.is_set() or self.port is None or self.submitted:raise ValueError("No active login")
            target=callback_target(self.port,value)
            self.submitted=True;self.link=None
        # Prevent callback replay and avoid logging the authorization code.
        class NoRedirect(HTTPRedirectHandler):
            def redirect_request(self,*a):return None
        try:
            with build_opener(ProxyHandler({}),NoRedirect()).open(Request(target),timeout=25) as r:
                r.read(8192)
        except Exception:
            self.cancelled.set()
            raise RuntimeError("Callback failed; start a new Samsung login") from None
    def run(self):
        with tempfile.TemporaryDirectory(prefix="st-oauth-") as td:
            temp=Path(td);portfile=temp/"port"
            env=auth_env(self.data,temp/"logs",portfile)
            p=subprocess.Popen(["smartthings","edge:drivers","--profile","default","-j"],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,env=env,umask=0o077)
            try:
                deadline=time.monotonic()+540
                while p.poll() is None and time.monotonic()<deadline and not self.cancelled.is_set():
                    if portfile.exists() and self.port is None:
                        port=int(portfile.read_text().strip())
                        link=authorize_link(port)
                        with self.lock:self.port=port;self.link=link
                    self.cancelled.wait(0.25)
                if self.cancelled.is_set() or p.poll()!=0:raise RuntimeError("Samsung login or Edge read permission check failed; retry or use PAT")
                # CLI completed the actual Edge inventory command successfully.
                (self.data/"oauth-cli"/"validated").touch(mode=0o600)
            finally:
                with self.lock:self.link=None;self.port=None
                if p.poll() is None:
                    p.terminate()
                    try:p.wait(timeout=5)
                    except subprocess.TimeoutExpired:p.kill();p.wait()
