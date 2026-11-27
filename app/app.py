"""Narxoz Shop web node. Reads the DB host and password from files on EVERY request,
so a repoint (config/db_host) or a password rotation needs no restart."""
import os, socket, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import psycopg2

ZONE = os.environ.get("ZONE", "?")
HOST_FILE = "/config/db_host"
PASS_FILE = "/run/secrets/app_db_password"

def read(path):
    with open(path) as f:
        return f.read().strip()

def db_status():
    try:
        conn = psycopg2.connect(host=read(HOST_FILE), dbname="app", user="app",
                                password=read(PASS_FILE), connect_timeout=1)
        with conn, conn.cursor() as cur:
            cur.execute("SELECT count(*) FROM notes")
            rows = cur.fetchone()[0]
        conn.close()
        return f"db=ok rows={rows}"
    except Exception as e:
        return "db=DOWN (" + str(e).strip().splitlines()[0][:60] + ")"

class H(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/health":
            body = "ok\n"
        else:
            body = (f"zone={ZONE} host={socket.gethostname()} uid={os.getuid()} "
                    f"{db_status()} checked {time.strftime('%H:%M:%S')}\n")
        b = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)
    def log_message(self, *a):
        pass

if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8000), H).serve_forever()
