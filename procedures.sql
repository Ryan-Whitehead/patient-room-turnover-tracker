-- ============================================================
-- procedures.sql -- business logic in the data tier
-- Run AFTER schema.sql and seed.sql:
--   mysql -u ronin -p turnover_tracker < procedures.sql
-- One-time (as root): SET PERSIST log_bin_trust_function_creators = 1;
-- Status ids: 1 Dirty, 2 Cleaning, 3 Inspection, 4 Ready
-- ============================================================

DROP TRIGGER   IF EXISTS trg_status_log_sync_room;
DROP PROCEDURE IF EXISTS request_turnover;
DROP PROCEDURE IF EXISTS claim_room;
DROP PROCEDURE IF EXISTS advance_status;
DROP PROCEDURE IF EXISTS record_inspection;
DROP PROCEDURE IF EXISTS admin_override;

DELIMITER //

-- ------------------------------------------------------------
-- TRIGGER: status_log is the source of truth. Whenever a row is
-- logged, copy its status onto the room so the board stays in sync.
-- ------------------------------------------------------------
CREATE TRIGGER trg_status_log_sync_room
AFTER INSERT ON status_log
FOR EACH ROW
BEGIN
  UPDATE rooms
     SET current_status_id = NEW.status_id
   WHERE room_id = (SELECT room_id
                      FROM turnover_requests
                     WHERE request_id = NEW.request_id);
END//

-- ------------------------------------------------------------
-- 1. A patient was discharged: open a request, room becomes Dirty.
--    Allowed: supervisor or admin. Room must currently be Ready.
-- ------------------------------------------------------------
CREATE PROCEDURE request_turnover(IN p_room_id INT UNSIGNED,
                                  IN p_emp_id  INT UNSIGNED)
BEGIN
  DECLARE v_role   VARCHAR(20) DEFAULT NULL;
  DECLARE v_status INT UNSIGNED DEFAULT NULL;
  DECLARE v_req    INT UNSIGNED;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN ROLLBACK; RESIGNAL; END;

  SELECT r.role_name INTO v_role
    FROM employees e JOIN roles r ON r.role_id = e.role_id
   WHERE e.emp_id = p_emp_id;
  IF v_role IS NULL OR v_role NOT IN ('supervisor','admin') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Only a supervisor or admin can request a turnover';
  END IF;

  START TRANSACTION;
  SELECT current_status_id INTO v_status
    FROM rooms WHERE room_id = p_room_id FOR UPDATE;      -- lock the room
  IF v_status IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Room not found';
  END IF;
  IF v_status <> 4 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Room already has an open turnover';
  END IF;

  INSERT INTO turnover_requests (room_id) VALUES (p_room_id);
  SET v_req = LAST_INSERT_ID();
  INSERT INTO status_log (request_id, status_id, changed_by)
       VALUES (v_req, 1, p_emp_id);                        -- trigger sets room = Dirty
  COMMIT;
  SELECT v_req AS request_id;
END//

-- ------------------------------------------------------------
-- 2. A tech claims a request. FOR UPDATE makes two techs queue:
--    the second one waits, then sees assigned_to is taken and fails.
--    Works for a fresh request (Dirty) and for a re-clean after a
--    failed inspection (Cleaning with no tech assigned).
-- ------------------------------------------------------------
CREATE PROCEDURE claim_room(IN p_request_id INT UNSIGNED,
                            IN p_emp_id     INT UNSIGNED)
BEGIN
  DECLARE v_role     VARCHAR(20) DEFAULT NULL;
  DECLARE v_status   INT UNSIGNED DEFAULT NULL;
  DECLARE v_assigned INT UNSIGNED DEFAULT NULL;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN ROLLBACK; RESIGNAL; END;

  SELECT r.role_name INTO v_role
    FROM employees e JOIN roles r ON r.role_id = e.role_id
   WHERE e.emp_id = p_emp_id;
  IF v_role IS NULL OR v_role <> 'tech' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Only a tech can claim a room';
  END IF;

  START TRANSACTION;
  SELECT rm.current_status_id, tr.assigned_to
    INTO v_status, v_assigned
    FROM turnover_requests tr
    JOIN rooms rm ON rm.room_id = tr.room_id
   WHERE tr.request_id = p_request_id
     FOR UPDATE;                                           -- lock request + room
  IF v_status IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Request not found';
  END IF;
  IF v_assigned IS NOT NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Room already claimed by another tech';
  END IF;
  IF v_status NOT IN (1, 2) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Request cannot be claimed in its current status';
  END IF;

  UPDATE turnover_requests SET assigned_to = p_emp_id
   WHERE request_id = p_request_id;
  IF v_status = 1 THEN                                     -- Dirty -> Cleaning
    INSERT INTO status_log (request_id, status_id, changed_by)
         VALUES (p_request_id, 2, p_emp_id);
  END IF;
  COMMIT;
END//

-- ------------------------------------------------------------
-- 3. The assigned tech finishes cleaning: Cleaning -> Inspection.
--    One step forward only, and only by the assigned tech.
-- ------------------------------------------------------------
CREATE PROCEDURE advance_status(IN p_request_id INT UNSIGNED,
                                IN p_emp_id     INT UNSIGNED)
BEGIN
  DECLARE v_status   INT UNSIGNED DEFAULT NULL;
  DECLARE v_assigned INT UNSIGNED DEFAULT NULL;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN ROLLBACK; RESIGNAL; END;

  START TRANSACTION;
  SELECT rm.current_status_id, tr.assigned_to
    INTO v_status, v_assigned
    FROM turnover_requests tr
    JOIN rooms rm ON rm.room_id = tr.room_id
   WHERE tr.request_id = p_request_id
     FOR UPDATE;
  IF v_status IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Request not found';
  END IF;
  IF v_assigned IS NULL OR v_assigned <> p_emp_id THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Only the assigned tech can advance this request';
  END IF;
  IF v_status <> 2 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Illegal transition: room must be Cleaning to send to Inspection';
  END IF;

  INSERT INTO status_log (request_id, status_id, changed_by)
       VALUES (p_request_id, 3, p_emp_id);
  COMMIT;
END//

-- ------------------------------------------------------------
-- 4. A supervisor inspects. Pass -> Ready. Fail -> back to Cleaning
--    with the tech unassigned so a new tech can claim it.
--    A tech can never pass inspections (role check), and a supervisor
--    cannot inspect a job assigned to themselves.
-- ------------------------------------------------------------
CREATE PROCEDURE record_inspection(IN p_request_id    INT UNSIGNED,
                                   IN p_supervisor_id INT UNSIGNED,
                                   IN p_passed        TINYINT,
                                   IN p_notes         VARCHAR(500))
BEGIN
  DECLARE v_role     VARCHAR(20) DEFAULT NULL;
  DECLARE v_status   INT UNSIGNED DEFAULT NULL;
  DECLARE v_assigned INT UNSIGNED DEFAULT NULL;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN ROLLBACK; RESIGNAL; END;

  SELECT r.role_name INTO v_role
    FROM employees e JOIN roles r ON r.role_id = e.role_id
   WHERE e.emp_id = p_supervisor_id;
  IF v_role IS NULL OR v_role NOT IN ('supervisor','admin') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Only a supervisor or admin can inspect';
  END IF;

  START TRANSACTION;
  SELECT rm.current_status_id, tr.assigned_to
    INTO v_status, v_assigned
    FROM turnover_requests tr
    JOIN rooms rm ON rm.room_id = tr.room_id
   WHERE tr.request_id = p_request_id
     FOR UPDATE;
  IF v_status IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Request not found';
  END IF;
  IF v_status <> 3 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Room is not awaiting inspection';
  END IF;
  IF v_assigned = p_supervisor_id THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'You cannot inspect your own work';
  END IF;

  -- the CHECK constraint rejects a failure with no notes
  INSERT INTO inspections (request_id, supervisor_id, passed, notes)
       VALUES (p_request_id, p_supervisor_id, p_passed, p_notes);

  IF p_passed = 1 THEN
    INSERT INTO status_log (request_id, status_id, changed_by)
         VALUES (p_request_id, 4, p_supervisor_id);        -- Ready
  ELSE
    UPDATE turnover_requests SET assigned_to = NULL
     WHERE request_id = p_request_id;
    INSERT INTO status_log (request_id, status_id, changed_by)
         VALUES (p_request_id, 2, p_supervisor_id);        -- back to Cleaning
  END IF;
  COMMIT;
END//

-- ------------------------------------------------------------
-- 5. Admin override: jump to any status. Logged with is_override = 1
--    so the audit trail shows the rules were bypassed and by whom.
-- ------------------------------------------------------------
CREATE PROCEDURE admin_override(IN p_request_id INT UNSIGNED,
                                IN p_status_id  INT UNSIGNED,
                                IN p_admin_id   INT UNSIGNED)
BEGIN
  DECLARE v_role VARCHAR(20) DEFAULT NULL;
  DECLARE v_req  INT UNSIGNED DEFAULT NULL;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN ROLLBACK; RESIGNAL; END;

  SELECT r.role_name INTO v_role
    FROM employees e JOIN roles r ON r.role_id = e.role_id
   WHERE e.emp_id = p_admin_id;
  IF v_role IS NULL OR v_role <> 'admin' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Only an admin can override';
  END IF;

  START TRANSACTION;
  SELECT request_id INTO v_req
    FROM turnover_requests WHERE request_id = p_request_id FOR UPDATE;
  IF v_req IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Request not found';
  END IF;

  INSERT INTO status_log (request_id, status_id, changed_by, is_override)
       VALUES (p_request_id, p_status_id, p_admin_id, 1);
  COMMIT;
END//

DELIMITER ;