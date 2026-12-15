"""Run once: ~250 realistic past turnovers so the report has data.
Writes directly (not via the functions) so timestamps can be in the past."""
import os
import random
from datetime import datetime, timedelta, timezone

import psycopg2

random.seed(354)
conn = psycopg2.connect(os.environ["DATABASE_URL"])
cur = conn.cursor()

cur.execute("SELECT count(*) FROM turnover_requests WHERE requested_at < now() - interval '1 day'")
if cur.fetchone()[0] > 50:
    raise SystemExit("History already exists. Re-run seed_pg.sql first if you want to regenerate it.")

# only rooms that are Ready right now, so we never disturb an open turnover
cur.execute("SELECT room_id FROM rooms WHERE current_status_id = 4")
rooms = [r[0] for r in cur.fetchall()]
techs, sups = [4, 5, 6, 7], [2, 3]
# the database stores UTC, so build the past in UTC too
now = datetime.now(timezone.utc).replace(tzinfo=None, microsecond=0)

starts = sorted(now - timedelta(days=random.randint(2, 30),
                                hours=random.randint(0, 23),
                                minutes=random.randint(0, 59))
                for _ in range(250))

for start in starts:
    room = random.choice(rooms)
    tech, sup = random.choice(techs), random.choice(sups)
    cur.execute("INSERT INTO turnover_requests (room_id, assigned_to, requested_at) "
                "VALUES (%s, %s, %s) RETURNING request_id", (room, tech, start))
    rid = cur.fetchone()[0]

    def log(status, who, at):
        cur.execute("INSERT INTO status_log (request_id, status_id, changed_at, changed_by) "
                    "VALUES (%s, %s, %s, %s)", (rid, status, at, who))

    t = start
    log(1, sup, t)
    t += timedelta(minutes=random.randint(3, 25));  log(2, tech, t)
    t += timedelta(minutes=random.randint(15, 45)); log(3, tech, t)
    if random.random() < 0.2:          # 1 in 5 fail the first inspection
        t += timedelta(minutes=random.randint(5, 20))
        cur.execute("INSERT INTO inspections (request_id, supervisor_id, passed, inspected_at, notes) "
                    "VALUES (%s, %s, FALSE, %s, %s)", (rid, sup, t, "Missed spots, re-clean"))
        t += timedelta(minutes=1);                      log(2, sup, t)
        t += timedelta(minutes=random.randint(10, 30)); log(3, tech, t)
    t += timedelta(minutes=random.randint(5, 20))
    cur.execute("INSERT INTO inspections (request_id, supervisor_id, passed, inspected_at) "
                "VALUES (%s, %s, TRUE, %s)", (rid, sup, t))
    t += timedelta(minutes=1);                          log(4, sup, t)

conn.commit()
print("Inserted", len(starts), "historical turnovers.")
