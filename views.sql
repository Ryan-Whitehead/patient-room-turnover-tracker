CREATE OR REPLACE VIEW v_board_counts AS
SELECT u.unit_id, u.name AS unit,
       SUM(rm.current_status_id = 1) AS dirty,
       SUM(rm.current_status_id = 2) AS cleaning,
       SUM(rm.current_status_id = 3) AS inspection,
       SUM(rm.current_status_id = 4) AS ready,
       COUNT(*)                      AS total
  FROM units u JOIN rooms rm ON rm.unit_id = u.unit_id
 GROUP BY u.unit_id, u.name;

CREATE OR REPLACE VIEW v_request_turnaround AS
SELECT tr.request_id, tr.room_id, rm.unit_id,
       MIN(CASE WHEN sl.status_id = 1 THEN sl.changed_at END) AS dirty_at,
       MAX(CASE WHEN sl.status_id = 4 THEN sl.changed_at END) AS ready_at
  FROM turnover_requests tr
  JOIN rooms rm      ON rm.room_id = tr.room_id
  JOIN status_log sl ON sl.request_id = tr.request_id
 GROUP BY tr.request_id, tr.room_id, rm.unit_id;

CREATE OR REPLACE VIEW v_turnaround_by_unit AS
SELECT u.unit_id, u.name AS unit,
       COUNT(*) AS completed,
       ROUND(AVG(TIMESTAMPDIFF(MINUTE, t.dirty_at, t.ready_at)), 1) AS avg_minutes
  FROM v_request_turnaround t
  JOIN units u ON u.unit_id = t.unit_id
 WHERE t.ready_at IS NOT NULL
 GROUP BY u.unit_id, u.name;