-- Tranches made before the approval steps took the quorum of the bank's groups
-- carry one approval for the heads and for the credit committee. Every step of
-- an open tranche that is not decided yet takes the quorum of its group now.
UPDATE bank_approval_steps s
SET required_approvals = g.required_approvals
FROM bank_tranches t
JOIN bank_groups g ON g.bank_id = t.bank_id
WHERE s.tranche_id = t.id AND t.outcome IS NULL AND s.status <> 'done'
  AND g.code = CASE s.code WHEN 'head' THEN 'heads' WHEN 'committee' THEN 'committee' END
  AND s.required_approvals <> g.required_approvals;
