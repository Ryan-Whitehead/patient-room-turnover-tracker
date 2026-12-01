# Patient Room Turnover Tracker

Three-tier relational database project (CSCI 354). Tracks hospital rooms through
Dirty, Cleaning, Inspection and Ready, with role-based access and an audit trail.

- **Data tier:** MySQL 8. Business rules live in stored procedures, a trigger and CHECK constraints.
- **Logic tier:** Flask. Handles login, role checks and calls the procedures.
- **Presentation tier:** Jinja templates.

## Setup

```bash
python3 -m venv venv && source venv/bin/activate
pip install flask mysql-connector-python

mysql -u root -p -e "CREATE DATABASE turnover_tracker"
mysql -u ronin -p turnover_tracker < schema.sql
mysql -u ronin -p turnover_tracker < seed.sql
mysql -u ronin -p turnover_tracker < procedures.sql
mysql -u ronin -p turnover_tracker < views.sql

export DB_PASSWORD=<your mysql password>
python set_passwords.py      # sets every demo account password to demo1234
python gen_history.py        # optional: 250 past turnovers for the report
python app.py
```

`procedures.sql` needs `log_bin_trust_function_creators = 1` on the MySQL server.

## Demo accounts (password `demo1234`)

| Role | Username |
|---|---|
| Admin | admin1 |
| Supervisor | sup1, sup2 |
| Tech | tech1 to tech4 |

## Files

| File | Purpose |
|---|---|
| schema.sql | 8 tables, keys, CHECK constraints |
| seed.sql | roles, statuses, 21 units, 388 rooms, employees |
| procedures.sql | trigger and 5 stored procedures |
| views.sql | board counts and turnaround reports |
| app.py | Flask routes |
| templates/, static/ | pages and styling |
