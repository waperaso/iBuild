-- A draw of an object the bank finances is decided and paid by the bank, in its
-- own cabinet. The old way of a draw (approve, record a payment, withdraw the
-- approval) must not be open for it to anyone on the developer side, whatever
-- role the developer gave its own people on the object. The developer side
-- cannot read the bank's tables, so this tells it whether the bank leads.
CREATE OR REPLACE FUNCTION request_bank_led(request uuid) RETURNS boolean
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM bank_tranches t WHERE t.request_id = request)
      OR EXISTS (
        SELECT 1 FROM funding_requests fr
        JOIN project_facilities f ON f.project_id = fr.project_id
        WHERE fr.id = request
      )
$$;
REVOKE ALL ON FUNCTION request_bank_led(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION request_bank_led(uuid) TO ibuild_app;
