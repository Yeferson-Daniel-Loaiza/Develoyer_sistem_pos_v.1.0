BEGIN;

ALTER TABLE public.tables
  ADD COLUMN IF NOT EXISTS is_active BOOLEAN NOT NULL DEFAULT true;

CREATE OR REPLACE FUNCTION public.get_business_employee_tables(p_slug TEXT, p_session_token TEXT)
RETURNS SETOF public.tables
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_business_id UUID;
BEGIN
  SELECT b.id INTO v_business_id
  FROM public.businesses b
  JOIN public.business_salon_access sa
    ON sa.business_id = b.id AND sa.access_enabled
  WHERE b.slug = lower(trim(p_slug))
    AND b.is_active;

  IF v_business_id IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.employee_sessions s
    JOIN public.employees e ON e.id = s.employee_id
    WHERE s.business_id = v_business_id
      AND s.token_hash = encode(
        extensions.digest(COALESCE(p_session_token, ''), 'sha256'),
        'hex'
      )
      AND s.revoked_at IS NULL
      AND s.expires_at > now()
      AND e.business_id = v_business_id
      AND e.is_active
  ) THEN
    RAISE EXCEPTION 'El acceso a este negocio no es válido o está cerrado.';
  END IF;

  RETURN QUERY
  SELECT t.*
  FROM public.tables t
  WHERE t.business_id = v_business_id
    AND t.is_active
  ORDER BY t.table_number;
END;
$$;

REVOKE ALL ON FUNCTION public.get_business_employee_tables(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_business_employee_tables(TEXT, TEXT) TO anon, authenticated;

COMMIT;
