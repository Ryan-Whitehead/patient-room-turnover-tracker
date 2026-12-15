"""Writes seed_pg.sql (PostgreSQL) with the same reference data as the MySQL seed."""
units = [('EMER',1,41,'BY'),('SICU',2,10,None),('3MNB',3,33,None),('3MOB',3,27,None),
         ('3MDR',3,21,None),('NICU',3,20,None),('5PED',5,12,None),('PICU',5,6,None),
         ('6B',6,30,None),('CCU',6,6,None),('6W',6,21,None),('ICU',7,12,None),
         ('7B',7,10,None),('7H',7,6,None),('7W',7,26,None),('8B',8,33,None),
         ('8W',8,22,None),('8WR',8,10,None),('9B',9,10,None),('9D',9,6,None),
         ('PACU',2,26,None)]

out = ["""-- seed_pg.sql: reference data (PostgreSQL). Run after schema_pg.sql.
-- Re-runnable: clears the tables and restarts their id counters first.
TRUNCATE inspections, status_log, turnover_requests, rooms, employees,
         units, statuses, roles RESTART IDENTITY CASCADE;

INSERT INTO roles (role_id, role_name) VALUES (1,'tech'),(2,'supervisor'),(3,'admin');

INSERT INTO statuses (status_id, name, sort_order) VALUES
  (1,'Dirty',1),(2,'Cleaning',2),(3,'Inspection',3),(4,'Ready',4);

-- password_hash is a placeholder; set_passwords.py writes real hashes.
INSERT INTO employees (emp_id, full_name, username, password_hash, role_id) VALUES
  (1,'Admin User','admin1','x',3),
  (2,'Sam Supervisor','sup1','x',2),
  (3,'Sara Supervisor','sup2','x',2),
  (4,'Tom Tech','tech1','x',1),
  (5,'Tina Tech','tech2','x',1),
  (6,'Tony Tech','tech3','x',1),
  (7,'Tia Tech','tech4','x',1);
"""]
out.append("INSERT INTO units (unit_id, name, floor) VALUES")
out.append(",\n".join(f"  ({i},'{n}',{f})" for i, (n, f, c, p) in enumerate(units, 1)) + ";\n")

rows = []
for i, (n, f, c, p) in enumerate(units, 1):
    for k in range(1, c + 1):
        rn = f"{p}{k:02d}" if p else f"{n}-{k:02d}"
        rows.append(f"  ({i},'{rn}',4)")
out.append("-- Every room starts Ready (status 4).")
out.append("INSERT INTO rooms (unit_id, room_number, current_status_id) VALUES")
out.append(",\n".join(rows) + ";\n")

out.append("""-- Explicit ids were inserted, so move each identity counter past them.
SELECT setval(pg_get_serial_sequence('roles','role_id'),         (SELECT MAX(role_id)   FROM roles));
SELECT setval(pg_get_serial_sequence('statuses','status_id'),    (SELECT MAX(status_id) FROM statuses));
SELECT setval(pg_get_serial_sequence('units','unit_id'),         (SELECT MAX(unit_id)   FROM units));
SELECT setval(pg_get_serial_sequence('employees','emp_id'),      (SELECT MAX(emp_id)    FROM employees));
""")
open('seed_pg.sql', 'w').write("\n".join(out))
print(len(rows), "rooms written")
