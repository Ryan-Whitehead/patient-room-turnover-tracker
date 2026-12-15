"""Run once: gives every seeded employee a real password hash (demo1234)."""
import os
import psycopg2
from werkzeug.security import generate_password_hash

conn = psycopg2.connect(os.environ["DATABASE_URL"])
cur = conn.cursor()
cur.execute("UPDATE employees SET password_hash = %s", (generate_password_hash("demo1234"),))
conn.commit()
print("Updated", cur.rowcount, "employees. Password for all: demo1234")
