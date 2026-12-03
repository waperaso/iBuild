-- Financing applications. A developer no longer attaches a bank to an object by
-- its tax number alone: it sends an application with the papers to one or
-- several banks on the platform, and only the bank's own decision opens the
-- credit line (project_facilities). A developer that already has a credit in a
-- bank asks that bank to confirm it the same way.

-- What a bank shows to developers in the catalog and whether it takes
-- applications through the platform at all.
CREATE TABLE bank_offers (
  bank_id uuid PRIMARY KEY REFERENCES companies (id),
  accepts boolean NOT NULL DEFAULT true,
  note text NOT NULL DEFAULT '',
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid REFERENCES users (id)
);

INSERT INTO bank_offers (bank_id)
SELECT company_id FROM bank_profiles
ON CONFLICT (bank_id) DO NOTHING;

CREATE TABLE credit_applications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  project_id uuid NOT NULL REFERENCES projects (id),
  developer_id uuid NOT NULL REFERENCES companies (id),
  -- Null while a draft: the banks are chosen at sending, one application each.
  bank_id uuid REFERENCES companies (id),
  target_bank_ids uuid[] NOT NULL DEFAULT '{}',
  kind text NOT NULL CHECK (kind IN ('new', 'existing')),
  status text NOT NULL DEFAULT 'draft' CHECK (
    status IN ('draft', 'submitted', 'in_review', 'info_requested', 'approved', 'declined', 'withdrawn')
  ),
  amount numeric(18, 2) CHECK (amount IS NULL OR amount > 0),
  term_months integer CHECK (term_months IS NULL OR (term_months > 0 AND term_months <= 360)),
  own_funds numeric(18, 2) CHECK (own_funds IS NULL OR own_funds >= 0),
  -- How much of the works the developer already built with its own money:
  -- decree UP-11 of 2025 opens a bank's credit line after 30 %.
  own_works_percent numeric(5, 2) CHECK (own_works_percent IS NULL OR own_works_percent BETWEEN 0 AND 100),
  -- The escrow account for buyers' money, when the object sells flats off-plan.
  escrow_note text NOT NULL DEFAULT '',
  -- The project's id in the state registry of construction (Shaffof qurilish).
  registry_id text NOT NULL DEFAULT '',
  purpose text NOT NULL DEFAULT '',
  agreement_no text NOT NULL DEFAULT '',
  agreement_date date,
  contact_name text NOT NULL DEFAULT '',
  contact_phone text NOT NULL DEFAULT '',
  consent_at timestamptz,
  consent_user_id uuid REFERENCES users (id),
  consent_version text NOT NULL DEFAULT '',
  consent_text text NOT NULL DEFAULT '',
  submitted_at timestamptz,
  info_request text NOT NULL DEFAULT '',
  decided_at timestamptz,
  decided_by uuid REFERENCES users (id),
  decision_ref text NOT NULL DEFAULT '',
  decision_note text NOT NULL DEFAULT '',
  approved_limit numeric(18, 2) CHECK (approved_limit IS NULL OR approved_limit > 0),
  approved_until date,
  facility_id uuid REFERENCES project_facilities (id),
  source_application_id uuid REFERENCES credit_applications (id),
  created_by uuid NOT NULL REFERENCES users (id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (status = 'draft' OR bank_id IS NOT NULL),
  CHECK (status = 'draft' OR consent_at IS NOT NULL)
);

-- One live application per object and bank.
CREATE UNIQUE INDEX credit_applications_live_idx ON credit_applications (project_id, bank_id)
  WHERE bank_id IS NOT NULL AND status IN ('submitted', 'in_review', 'info_requested');
CREATE INDEX credit_applications_bank_idx ON credit_applications (bank_id, status);
CREATE INDEX credit_applications_project_idx ON credit_applications (project_id);

CREATE TABLE credit_application_files (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  application_id uuid NOT NULL REFERENCES credit_applications (id) ON DELETE CASCADE,
  doc_code text NOT NULL,
  storage_path text NOT NULL,
  file_name text NOT NULL,
  content_type text NOT NULL,
  size_bytes integer NOT NULL CHECK (size_bytes > 0),
  sha256 text NOT NULL DEFAULT '',
  -- Files sent with the application stay; a file added later answers a request.
  added_after_submit boolean NOT NULL DEFAULT false,
  author_user_id uuid NOT NULL REFERENCES users (id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX credit_application_files_app_idx ON credit_application_files (application_id, doc_code);

-- The history both sides see: sent, opened, papers asked for, answered, decided.
CREATE TABLE credit_application_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  application_id uuid NOT NULL REFERENCES credit_applications (id) ON DELETE CASCADE,
  actor_user_id uuid REFERENCES users (id),
  side text NOT NULL CHECK (side IN ('developer', 'bank', 'platform')),
  action text NOT NULL,
  note text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX credit_application_events_app_idx ON credit_application_events (application_id, created_at);

-- A loan source of an object belongs to a bank, so a tranche paid from it goes
-- to that bank and not to whichever bank of the object comes first.
ALTER TABLE funding_sources ADD COLUMN bank_id uuid REFERENCES companies (id);

UPDATE funding_sources s SET bank_id = f.bank_id
FROM project_facilities f
WHERE s.kind = 'loan' AND s.bank_id IS NULL AND f.project_id = s.project_id
  AND (SELECT count(*) FROM project_facilities x WHERE x.project_id = s.project_id) = 1;

-- Only the server's owner connection works with these tables; handlers check
-- who may see what. The application role gets nothing.
ALTER TABLE bank_offers ENABLE ROW LEVEL SECURITY;
ALTER TABLE credit_applications ENABLE ROW LEVEL SECURITY;
ALTER TABLE credit_application_files ENABLE ROW LEVEL SECURITY;
ALTER TABLE credit_application_events ENABLE ROW LEVEL SECURITY;
