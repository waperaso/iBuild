ALTER TABLE credit_applications
  ADD COLUMN assisted boolean NOT NULL DEFAULT false,
  ADD COLUMN suggested_bank_name text NOT NULL DEFAULT '';

ALTER TABLE project_facilities ADD COLUMN retired_at timestamptz;

CREATE UNIQUE INDEX credit_applications_assisted_draft_idx
  ON credit_applications (project_id)
  WHERE assisted AND status = 'draft';

CREATE TABLE bank_connection_corrections (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  facility_id uuid NOT NULL REFERENCES project_facilities (id),
  requested_by uuid NOT NULL REFERENCES users (id),
  reason text NOT NULL CHECK (length(trim(reason)) BETWEEN 1 AND 1000),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'declined')),
  created_at timestamptz NOT NULL DEFAULT now(),
  decided_at timestamptz,
  decided_by uuid REFERENCES users (id),
  decision_note text NOT NULL DEFAULT ''
);

ALTER TABLE bank_connection_corrections ENABLE ROW LEVEL SECURITY;

CREATE UNIQUE INDEX bank_connection_corrections_pending_idx
  ON bank_connection_corrections (facility_id)
  WHERE status = 'pending';

ALTER POLICY project_bank_read ON projects
  USING (EXISTS (
    SELECT 1 FROM project_facilities f
    WHERE f.project_id = projects.id AND f.bank_id = app_bank_id() AND f.retired_at IS NULL
  ));

CREATE OR REPLACE FUNCTION request_bank_led(request uuid) RETURNS boolean
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM bank_tranches t WHERE t.request_id = request)
      OR EXISTS (
        SELECT 1 FROM funding_requests fr
        JOIN project_facilities f ON f.project_id = fr.project_id AND f.retired_at IS NULL
        WHERE fr.id = request
      )
$$;

CREATE FUNCTION funding_source_retired(project uuid, bank uuid) RETURNS boolean
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM project_facilities f
    WHERE f.project_id = project AND f.bank_id = bank AND f.retired_at IS NOT NULL
  )
$$;
REVOKE ALL ON FUNCTION funding_source_retired(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION funding_source_retired(uuid, uuid) TO ibuild_app;

-- Serialize a new submission against retiring a line for the same object.
CREATE FUNCTION check_financing_connection_on_submit() RETURNS trigger
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
  BEGIN
    PERFORM pg_advisory_xact_lock(hashtextextended(NEW.project_id::text, 42));
    IF EXISTS (
      SELECT 1 FROM draw_source_uses u JOIN funding_sources s ON s.id = u.source_id
      WHERE u.request_id = NEW.id AND u.amount > 0 AND funding_source_retired(s.project_id, s.bank_id)
    ) THEN
      RAISE EXCEPTION USING ERRCODE = '23514', CONSTRAINT = 'draw_active_financing_connection',
        MESSAGE = 'Draw uses a closed financing connection';
    END IF;
    RETURN NEW;
  END
$$;
REVOKE ALL ON FUNCTION check_financing_connection_on_submit() FROM PUBLIC;

CREATE TRIGGER draw_active_financing_connection
  BEFORE UPDATE OF status ON funding_requests
  FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status IN ('submitted', 'tech_approved'))
  EXECUTE FUNCTION check_financing_connection_on_submit();
