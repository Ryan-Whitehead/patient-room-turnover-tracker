
SET FOREIGN_KEY_CHECKS = 0;
DROP TABLE IF EXISTS inspections, status_log, turnover_requests,
                     rooms, employees, units, statuses, roles;
SET FOREIGN_KEY_CHECKS = 1;

-- ------------------------------------------------------------
-- Lookup tables (3NF: names live in one place, rows reference ids)
-- ------------------------------------------------------------
CREATE TABLE roles (
  role_id    INT UNSIGNED NOT NULL AUTO_INCREMENT,
  role_name  VARCHAR(20)  NOT NULL,
  PRIMARY KEY (role_id),
  UNIQUE KEY uq_roles_name (role_name)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE statuses (
  status_id   INT UNSIGNED     NOT NULL AUTO_INCREMENT,
  name        VARCHAR(20)      NOT NULL,
  sort_order  TINYINT UNSIGNED NOT NULL,
  PRIMARY KEY (status_id),
  UNIQUE KEY uq_statuses_name (name),
  UNIQUE KEY uq_statuses_sort (sort_order)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- ------------------------------------------------------------
-- Core tables
-- ------------------------------------------------------------
CREATE TABLE units (
  unit_id  INT UNSIGNED NOT NULL AUTO_INCREMENT,
  name     VARCHAR(50)  NOT NULL,
  floor    TINYINT      NOT NULL,
  PRIMARY KEY (unit_id),
  UNIQUE KEY uq_units_name (name)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE employees (
  emp_id         INT UNSIGNED NOT NULL AUTO_INCREMENT,
  full_name      VARCHAR(100) NOT NULL,
  username       VARCHAR(50)  NOT NULL,
  password_hash  VARCHAR(255) NOT NULL,
  role_id        INT UNSIGNED NOT NULL,
  PRIMARY KEY (emp_id),
  UNIQUE KEY uq_employees_username (username),
  KEY ix_employees_role (role_id),
  CONSTRAINT fk_employees_role
    FOREIGN KEY (role_id) REFERENCES roles (role_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- current_status_id is a deliberate denormalization: it is derivable from
-- status_log, but keeping it here makes the live board a cheap single query.
-- The trigger (procedures.sql) keeps it in sync.
CREATE TABLE rooms (
  room_id            INT UNSIGNED NOT NULL AUTO_INCREMENT,
  unit_id            INT UNSIGNED NOT NULL,
  room_number        VARCHAR(10)  NOT NULL,
  current_status_id  INT UNSIGNED NOT NULL,
  PRIMARY KEY (room_id),
  UNIQUE KEY uq_rooms_unit_number (unit_id, room_number),
  KEY ix_rooms_status (current_status_id),
  CONSTRAINT fk_rooms_unit
    FOREIGN KEY (unit_id) REFERENCES units (unit_id),
  CONSTRAINT fk_rooms_status
    FOREIGN KEY (current_status_id) REFERENCES statuses (status_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- assigned_to is NULL until a tech claims the request. After a failed
-- inspection it is overwritten with the newly assigned tech; the history
-- of who did what lives in status_log.changed_by.
CREATE TABLE turnover_requests (
  request_id    INT UNSIGNED NOT NULL AUTO_INCREMENT,
  room_id       INT UNSIGNED NOT NULL,
  assigned_to   INT UNSIGNED NULL,
  requested_at  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (request_id),
  KEY ix_requests_room (room_id),
  KEY ix_requests_assigned (assigned_to),
  CONSTRAINT fk_requests_room
    FOREIGN KEY (room_id) REFERENCES rooms (room_id),
  CONSTRAINT fk_requests_assigned
    FOREIGN KEY (assigned_to) REFERENCES employees (emp_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- Audit trail: one row per status change, never updated or deleted.
-- is_override = 1 marks an admin bypassing the normal transition rules.
CREATE TABLE status_log (
  log_id       INT UNSIGNED NOT NULL AUTO_INCREMENT,
  request_id   INT UNSIGNED NOT NULL,
  status_id    INT UNSIGNED NOT NULL,
  changed_at   DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  changed_by   INT UNSIGNED NOT NULL,
  is_override  TINYINT(1)   NOT NULL DEFAULT 0,
  PRIMARY KEY (log_id),
  KEY ix_log_request_time (request_id, changed_at),
  KEY ix_log_status (status_id),
  KEY ix_log_changed_by (changed_by),
  CONSTRAINT fk_log_request
    FOREIGN KEY (request_id) REFERENCES turnover_requests (request_id),
  CONSTRAINT fk_log_status
    FOREIGN KEY (status_id) REFERENCES statuses (status_id),
  CONSTRAINT fk_log_changed_by
    FOREIGN KEY (changed_by) REFERENCES employees (emp_id),
  CONSTRAINT chk_log_override CHECK (is_override IN (0, 1))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- One row per inspection attempt (1:N per request, so re-inspections
-- after a failure are new rows). A failed inspection must have notes.
CREATE TABLE inspections (
  inspection_id  INT UNSIGNED NOT NULL AUTO_INCREMENT,
  request_id     INT UNSIGNED NOT NULL,
  supervisor_id  INT UNSIGNED NOT NULL,
  passed         TINYINT(1)   NOT NULL,
  inspected_at   DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  notes          VARCHAR(500) NULL,
  PRIMARY KEY (inspection_id),
  KEY ix_insp_request (request_id),
  KEY ix_insp_supervisor (supervisor_id),
  CONSTRAINT fk_insp_request
    FOREIGN KEY (request_id) REFERENCES turnover_requests (request_id),
  CONSTRAINT fk_insp_supervisor
    FOREIGN KEY (supervisor_id) REFERENCES employees (emp_id),
  CONSTRAINT chk_insp_passed CHECK (passed IN (0, 1)),
  CONSTRAINT chk_fail_requires_notes
    CHECK (passed = 1 OR (notes IS NOT NULL AND CHAR_LENGTH(TRIM(notes)) > 0))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;