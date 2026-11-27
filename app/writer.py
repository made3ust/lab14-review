"""Writer: inserts one note every 0.5 s and prints the id of every COMMITTED row.
It reads db_host and the password only when it (re)connects."""
import time, sys, psycopg2

def read(p):
    with open(p) as f:
        return f.read().strip()

def log(msg):
    print(time.strftime("%H:%M:%S") + f".{int(time.time()*1000)%1000:03d} {msg}", flush=True)

conn = None
while True:
    try:
        if conn is None:
            host = read("/config/db_host")
            conn = psycopg2.connect(host=host, dbname="app", user="app",
                                    password=read("/run/secrets/app_db_password"), connect_timeout=1)
            conn.autocommit = True
            log(f"connected to {host} (password read from file now)")
        with conn.cursor() as cur:
            cur.execute("INSERT INTO notes(body) VALUES ('order ' || now()) RETURNING id")
            log(f"wrote id={cur.fetchone()[0]}")
    except Exception as e:
        log("write FAILED: " + str(e).strip().splitlines()[0][:80])
        try:
            conn and conn.close()
        except Exception:
            pass
        conn = None
    time.sleep(0.5)
