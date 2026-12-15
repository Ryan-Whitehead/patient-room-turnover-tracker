-- procedures_pg.sql: business logic in the data tier (PostgreSQL)
-- Run AFTER schema_pg.sql and seed_pg.sql.
-- Status ids: 1 Dirty, 2 Cleaning, 3 Inspection, 4 Ready
-- Each function is atomic: if it raises an exception, all its changes roll back.

DROP TRIGGER  IF EXISTS trg_status_log_sync_room ON status_log;
DROP FUNCTION IF EXISTS fn_status_log_sync_room();
DROP FUNCTION IF EXISTS request_turnover(INT, INT);
DROP FUNCTION IF EXISTS claim_room(INT, INT);
DROP FUNCTION IF EXISTS advance_status(INT, INT);
DROP FUNCTION IF EXISTS record_inspection(INT, INT, BOOLEAN, VARCHAR);
DROP FUNCTION IF EXISTS admin_override(INT, INT, INT);

-- TRIGGER: status_log is the source of truth. Whenever a row is logged,
-- copy its status onto the room so the board stays in sync.
CREATE FUNCTION fn_status_log_sync_room() RETURNS trigger AS $$
BEGIN
  UPDATE rooms
     SET current_status_id = NEW.status_id
   WHERE room_id = (SELECT room_id
                      FROM turnover_requests
                     WHERE request_id = NEW.request_id);
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_status_log_sync_room
AFTER INSERT ON status_log
FOR EACH ROW EXECUTE FUNCTION fn_status_log_sync_room();

-- 1. A patient was discharged: open a request, room becomes Dirty.
--    Allowed: supervisor or admin. Room must currently be Ready.
CREATE FUNCTION request_turnover(p_room_id INT, p_emp_id INT) RETURNS INT AS $$
DECLARE
  v_role   VARCHAR(20);
  v_status INT;
  v_req    INT;
BEGIN
  SELECT r.role_name INTO v_role
    FROM employees e JOIN roles r ON r.role_id = e.role_id
   WHERE e.emp_id = p_emp_id;
  IF v_role IS NULL OR v_role NOT IN ('supervisor','admin') THEN
    RAISE EXCEPTION 'Only a supervisor or admin can request a turnover';
  END IF;

  SELECT current_status_id INTO v_status
    FROM rooms WHERE room_id = p_room_id FOR UPDATE;      -- lock the room
  IF v_status IS NULL THEN
    RAISE EXCEPTION 'Room not found';
  END IF;
  IF v_status <> 4 THEN
    RAISE EXCEPTION 'Room already has an open turnover';
  END IF;

  INSERT INTO turnover_requests (room_id) VALUES (p_room_id)
  RETURNING request_id INTO v_req;
  INSERT INTO status_log (request_id, status_id, changed_by)
       VALUES (v_req, 1, p_emp_id);                        -- trigger sets room = Dirty
  RETURN v_req;
END;
$$ LANGUAGE plpgsql;

-- 2. A tech claims a request. FOR UPDATE makes two techs queue:
--    the second one waits, then sees assigned_to is taken and fails.
--    Works for a fresh request (Dirty) and for a re-clean after a
--    failed inspection (Cleaning with no tech assigned).
CREATE FUNCTION claim_room(p_request_id INT, p_emp_id INT) RETURNS void AS $$
DECLARE
  v_role     VARCHAR(20);
  v_status   INT;
  v_assigned INT;
BEGIN
  SELECT r.role_name INTO v_role
    FROM employees e JOIN roles r ON r.role_id = e.role_id
   WHERE e.emp_id = p_emp_id;
  IF v_role IS NULL OR v_role <> 'tech' THEN
    RAISE EXCEPTION 'Only a tech can claim a room';
  END IF;

  SELECT rm.current_status_id, tr.assigned_to
    INTO v_status, v_assigned
    FROM turnover_requests tr
    JOIN rooms rm ON rm.room_id = tr.room_id
   WHERE tr.request_id = p_request_id
     FOR UPDATE;                                           -- lock request + room
  IF v_status IS NULL THEN
    RAISE EXCEPTION 'Request not found';
  END IF;
  IF v_assigned IS NOT NULL THEN
    RAISE EXCEPTION 'Room already claimed by another tech';
  END IF;
  IF v_status NOT IN (1, 2) THEN
    RAISE EXCEPTION 'Request cannot be claimed in its current status';
  END IF;

  UPDATE turnover_requests SET assigned_to = p_emp_id
   WHERE request_id = p_request_id;
  IF v_status = 1 THEN                                     -- Dirty -> Cleaning
    INSERT INTO status_log (request_id, status_id, changed_by)
         VALUES (p_request_id, 2, p_emp_id);
  END IF;
END;
$$ LANGUAGE plpgsql;

-- 3. The assigned tech finishes cleaning: Cleaning -> Inspection.
--    One step forward only, and only by the assigned tech.
CREATE FUNCTION advance_status(p_request_id INT, p_emp_id INT) RETURNS void AS $$
DECLARE
  v_status   INT;
  v_assigned INT;
BEGIN
  SELECT rm.current_status_id, tr.assigned_to
    INTO v_status, v_assigned
    FROM turnover_requests tr
    JOIN rooms rm ON rm.room_id = tr.room_id
   WHERE tr.request_id = p_request_id
     FOR UPDATE;
  IF v_status IS NULL THEN
    RAISE EXCEPTION 'Request not found';
  END IF;
  IF v_assigned IS NULL OR v_assigned <> p_emp_id THEN
    RAISE EXCEPTION 'Only the assigned tech can advance this request';
  END IF;
  IF v_status <> 2 THEN
    RAISE EXCEPTION 'Illegal transition: room must be Cleaning to send to Inspection';
  END IF;

  INSERT INTO status_log (request_id, status_id, changed_by)
       VALUES (p_request_id, 3, p_emp_id);
END;
$$ LANGUAGE plpgsql;

-- 4. A supervisor inspects. Pass -> Ready. Fail -> back to Cleaning
--    with the tech unassigned so a new tech can claim it.
CREATE FUNCTION record_inspection(p_request_id    INT,
                                  p_supervisor_id INT,
                                  p_passed        BOOLEAN,
                                  p_notes         VARCHAR) RETURNS void AS $$
DECLARE
  v_role     VARCHAR(20);
  v_status   INT;
  v_assigned INT;
BEGIN
  SELECT r.role_name INTO v_role
    FROM employees e JOIN roles r ON r.role_id = e.role_id
   WHERE e.emp_id = p_supervisor_id;
  IF v_role IS NULL OR v_role NOT IN ('supervisor','admin') THEN
    RAISE EXCEPTION 'Only a supervisor or admin can inspect';
  END IF;

  SELECT rm.current_status_id, tr.assigned_to
    INTO v_status, v_assigned
    FROM turnover_requests tr
    JOIN rooms rm ON rm.room_id = tr.room_id
   WHERE tr.request_id = p_request_id
     FOR UPDATE;
  IF v_status IS NULL THEN
    RAISE EXCEPTION 'Request not found';
  END IF;
  IF v_status <> 3 THEN
    RAISE EXCEPTION 'Room is not awaiting inspection';
  END IF;
  IF v_assigned = p_supervisor_id THEN
    RAISE EXCEPTION 'You cannot inspect your own work';
  END IF;

  -- the CHECK constraint rejects a failure with no notes
  INSERT INTO inspections (request_id, supervisor_id, passed, notes)
       VALUES (p_request_id, p_supervisor_id, p_passed, p_notes);

  IF p_passed THEN
    INSERT INTO status_log (request_id, status_id, changed_by)
         VALUES (p_request_id, 4, p_supervisor_id);        -- Ready
  ELSE
    UPDATE turnover_requests SET assigned_to = NULL
     WHERE request_id = p_request_id;
    INSERT INTO status_log (request_id, status_id, changed_by)
         VALUES (p_request_id, 2, p_supervisor_id);        -- back to Cleaning
  END IF;
END;
$$ LANGUAGE plpgsql;

-- 5. Admin override: jump to any status. Logged with is_override = TRUE
--    so the audit trail shows the rules were bypassed and by whom.
CREATE FUNCTION admin_override(p_request_id INT, p_status_id INT, p_admin_id INT)
RETURNS void AS $$
DECLARE
  v_role VARCHAR(20);
  v_req  INT;
BEGIN
  SELECT r.role_name INTO v_role
    FROM employees e JOIN roles r ON r.role_id = e.role_id
   WHERE e.emp_id = p_admin_id;
  IF v_role IS NULL OR v_role <> 'admin' THEN
    RAISE EXCEPTION 'Only an admin can override';
  END IF;

  SELECT request_id INTO v_req
    FROM turnover_requests WHERE request_id = p_request_id FOR UPDATE;
  IF v_req IS NULL THEN
    RAISE EXCEPTION 'Request not found';
  END IF;

  INSERT INTO status_log (request_id, status_id, changed_by, is_override)
       VALUES (p_request_id, p_status_id, p_admin_id, TRUE);
END;
$$ LANGUAGE plpgsql;
