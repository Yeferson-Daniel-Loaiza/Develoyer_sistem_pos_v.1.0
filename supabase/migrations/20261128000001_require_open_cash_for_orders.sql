BEGIN;

CREATE OR REPLACE FUNCTION public.is_business_cash_open(
  p_slug TEXT,
  p_session_token TEXT
)
RETURNS BOOLEAN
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
    ON sa.business_id = b.id
   AND sa.access_enabled
  WHERE b.slug = lower(trim(p_slug))
    AND b.is_active
    AND EXISTS (
      SELECT 1
      FROM public.employee_sessions s
      JOIN public.employees e ON e.id = s.employee_id
      WHERE s.business_id = b.id
        AND s.token_hash = encode(extensions.digest(COALESCE(p_session_token, ''), 'sha256'), 'hex')
        AND s.revoked_at IS NULL
        AND s.expires_at > now()
        AND e.business_id = b.id
        AND e.is_active
    );

  IF v_business_id IS NULL THEN
    RAISE EXCEPTION 'El acceso a este negocio no es válido o está cerrado.';
  END IF;

  RETURN EXISTS (
    SELECT 1
    FROM public.cash_registers
    WHERE business_id = v_business_id
      AND status = 'open'
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.require_open_cash_register_for_order()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.business_id IS NULL THEN
    RAISE EXCEPTION 'No se pudo identificar el negocio para validar la caja.';
  END IF;

  PERFORM 1
  FROM public.cash_registers
  WHERE business_id = NEW.business_id
    AND status = 'open'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No se pueden crear pedidos porque no hay una caja abierta.';
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS require_open_cash_register_for_order ON public.orders;
CREATE TRIGGER require_open_cash_register_for_order
  BEFORE INSERT ON public.orders
  FOR EACH ROW
  EXECUTE FUNCTION public.require_open_cash_register_for_order();

REVOKE ALL ON FUNCTION public.is_business_cash_open(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_business_cash_open(TEXT, TEXT) TO anon, authenticated;

COMMIT;
