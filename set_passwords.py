import mysql.connector
from werkzeug.security import generate_password_hash

conn = mysql.connector.connect(host="localhost", user="ronin",
                               password=os.environ["DB_PASSWORD"], database="turnover_tracker")
cur = conn.cursor()
cur.execute("UPDATE employees SET password_hash = %s",
            (generate_password_hash("demo1234"),))
conn.commit()
print("updated", cur.rowcount)