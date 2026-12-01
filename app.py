from flask import Flask, render_template, request, redirect, url_for, session, flash
from werkzeug.security import check_password_hash
import mysql.connector
from functools import wraps
import os

app = Flask(__name__)
app.secret_key = os.environ.get("SECRET_KEY", "dev-only-change-me")


def get_conn():
    return mysql.connector.connect(
        host="localhost",
        user="ronin",
        password=os.environ["DB_PASSWORD"],
        database="turnover_tracker",
    )


def query(sql, args=()):
    conn = get_conn()
    try:
        cur = conn.cursor(dictionary=True)
        cur.execute(sql, args)
        return cur.fetchall()
    finally:
        conn.close()


def call(proc, args):
    conn = get_conn()
    try:
        cur = conn.cursor()
        cur.callproc(proc, args)
        list(cur.stored_results())
        conn.commit()
        return True
    except mysql.connector.Error as e:
        flash(e.msg)
        return False
    finally:
        conn.close()


def role_required(*roles):
    def deco(fn):
        @wraps(fn)
        def wrapper(*args, **kwargs):
            if "emp_id" not in session:
                return redirect(url_for("login"))
            if session["role"] not in roles:
                flash("You do not have access to that page.")
                return redirect(url_for("home"))
            return fn(*args, **kwargs)
        return wrapper
    return deco


# Only a room's latest request can still be open, so we keep just that one.
OPEN_REQUESTS = """
SELECT tr.request_id, u.name AS unit, rm.room_number,
       rm.current_status_id AS status_id, s.name AS status,
       e.full_name AS tech, tr.requested_at
  FROM turnover_requests tr
  JOIN rooms rm    ON rm.room_id = tr.room_id
  JOIN units u     ON u.unit_id = rm.unit_id
  JOIN statuses s  ON s.status_id = rm.current_status_id
  LEFT JOIN employees e ON e.emp_id = tr.assigned_to
 WHERE rm.current_status_id <> 4
   AND tr.request_id = (SELECT MAX(request_id) FROM turnover_requests
                         WHERE room_id = rm.room_id)
"""


@app.route("/units")
def units():
    conn = get_conn()
    try:
        cur = conn.cursor(dictionary=True)
        cur.execute("SELECT unit_id, name, floor FROM units ORDER BY unit_id")
        rows = cur.fetchall()
    finally:
        conn.close()
    return "<br>".join(f"{r['unit_id']}. {r['name']} (floor {r['floor']})" for r in rows)


@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "POST":
        rows = query(
            """SELECT e.emp_id, e.full_name, e.password_hash, r.role_name
                 FROM employees e JOIN roles r ON r.role_id = e.role_id
                WHERE e.username = %s""",
            (request.form["username"],),
        )
        if rows and check_password_hash(rows[0]["password_hash"], request.form["password"]):
            session.clear()
            session["emp_id"] = rows[0]["emp_id"]
            session["name"] = rows[0]["full_name"]
            session["role"] = rows[0]["role_name"]
            return redirect(url_for("home"))
        flash("Wrong username or password.")
    return render_template("login.html")


@app.route("/")
def home():
    if "emp_id" not in session:
        return redirect(url_for("login"))
    return redirect(url_for("tech" if session["role"] == "tech" else "board"))


@app.route("/logout")
def logout():
    session.clear()
    return redirect(url_for("login"))


@app.route("/board")
@role_required("supervisor", "admin")
def board():
    active = query(OPEN_REQUESTS + " ORDER BY u.unit_id, rm.room_number")
    by_status = {1: [], 2: [], 3: []}
    for r in active:
        by_status[r["status_id"]].append(r)
    ready = query("""SELECT rm.room_id, u.name AS unit, rm.room_number
                       FROM rooms rm JOIN units u ON u.unit_id = rm.unit_id
                      WHERE rm.current_status_id = 4
                      ORDER BY u.unit_id, rm.room_number""")
    units = query("SELECT * FROM v_board_counts ORDER BY unit_id")
    return render_template("board.html", by_status=by_status, ready=ready, units=units)


@app.post("/request")
@role_required("supervisor", "admin")
def request_turnover():
    unit, _, number = request.form["room"].partition(" / ")
    rows = query(
        """SELECT rm.room_id
             FROM rooms rm JOIN units u ON u.unit_id = rm.unit_id
            WHERE u.name = %s AND rm.room_number = %s""",
        (unit.strip(), number.strip()),
    )
    if not rows:
        flash("Pick a room from the list.")
        return redirect(url_for("board"))
    if call("request_turnover", (rows[0]["room_id"], session["emp_id"])):
        flash("Turnover requested. Room is now Dirty.")
    return redirect(url_for("board"))

@app.post("/inspect")
@role_required("supervisor", "admin")
def inspect():
    passed = 1 if request.form["result"] == "pass" else 0
    notes = request.form.get("notes", "").strip() or None
    if call("record_inspection", (int(request.form["request_id"]),
                                  session["emp_id"], passed, notes)):
        flash("Inspection passed. Room is Ready." if passed
              else "Inspection failed. Room sent back to Cleaning.")
    return redirect(url_for("board"))

@app.post("/override")
@role_required("admin")
def override():
    if call("admin_override", (int(request.form["request_id"]),
                               int(request.form["status_id"]), session["emp_id"])):
        flash("Override recorded in the audit log.")
    return redirect(url_for("board"))

@app.route("/report")
@role_required("supervisor", "admin")
def report():
    rows = query("SELECT * FROM v_turnaround_by_unit ORDER BY avg_minutes DESC")
    return render_template("report.html", rows=rows)

@app.route("/tech")
@role_required("tech")
def tech():
    #unclaimed rooms
    avail = query(OPEN_REQUESTS + """ AND tr.assigned_to IS NULL
                                      AND rm.current_status_id IN (1,2)
                                      ORDER BY tr.requested_at""")
    mine = query(OPEN_REQUESTS + """AND tr.assigned_to = %s
                                    ORDER BY tr.requested_at""", (session["emp_id"],))
    return render_template("tech.html", avail=avail, mine=mine)

@app.post("/claim")
@role_required("tech")
def claim():
    if call("claim_room", (int(request.form["request_id"]), session["emp_id"])):
        flash("Room claimed. Start cleaning.")
    return redirect(url_for("tech"))


@app.post("/advance")
@role_required("tech")
def advance():
    if call("advance_status", (int(request.form["request_id"]), session["emp_id"])):
        flash("Sent to inspection.")
    return redirect(url_for("tech"))


if __name__ == "__main__":
    app.run(debug=True)

