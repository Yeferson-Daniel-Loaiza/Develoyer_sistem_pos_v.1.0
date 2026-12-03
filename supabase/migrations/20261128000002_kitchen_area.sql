BEGIN;

CREATE TABLE IF NOT EXISTS public.business_kitchen_settings (
  business_id UUID PRIMARY KEY REFERENCES public.businesses(id) ON DELETE CASCADE,
  pin_hash TEXT NOT NULL,
  failed_login_attempts INTEGER NOT NULL DEFAULT 0 CHECK (failed_login_attempts >= 0),
  locked_until TIMESTAMPTZ,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID REFERENCES auth.users(id)
);

CREATE TABLE IF NOT EXISTS public.business_kitchen_sessions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  token_hash TEXT NOT NULL UNIQUE,
  expires_at TIMESTAMPTZ NOT NULL,
  revoked_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_business_kitchen_sessions_active
  ON public.business_kitchen_sessions (business_id, expires_at)
  WHERE revoked_at IS NULL;

ALTER TABLE public.business_kitchen_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.business_kitchen_sessions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.business_kitchen_settings, public.business_kitchen_sessions
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.set_business_kitchen_pin(
  p_business_id UUID,
  p_pin TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT public.is_business_admin(p_business_id) THEN
    RAISE EXCEPTION 'No tienes permisos para configurar el PIN de cocina.';
  END IF;
  IF p_pin IS NULL OR p_pin !~ '^[0-9]{6,8}$' THEN
    RAISE EXCEPTION 'El PIN debe tener entre 6 y 8 dígitos.';
  END IF;

  INSERT INTO public.business_kitchen_settings (
    business_id, pin_hash, failed_login_attempts, locked_until, updated_at, updated_by
  )
  VALUES (
    p_business_id, extensions.crypt(p_pin, extensions.gen_salt('bf', 12)), 0, NULL, now(), auth.uid()
  )
  ON CONFLICT (business_id) DO UPDATE
    SET pin_hash = EXCLUDED.pin_hash,
        failed_login_attempts = 0,
        locked_until = NULL,
        updated_at = now(),
        updated_by = auth.uid();

  UPDATE public.business_kitchen_sessions
  SET revoked_at = COALESCE(revoked_at, now())
  WHERE business_id = p_business_id AND revoked_at IS NULL;

  RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION public.business_kitchen_sign_in(
  p_slug TEXT,
  p_pin TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_business_id UUID;
  v_settings public.business_kitchen_settings%ROWTYPE;
  v_session_token TEXT;
  v_expires_at TIMESTAMPTZ;
BEGIN
  SELECT b.id INTO v_business_id
  FROM public.businesses b
  WHERE b.slug = lower(trim(COALESCE(p_slug, '')))
    AND b.is_active = true;

  IF v_business_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'message', 'El comercio no está disponible.');
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.cash_registers cr
    WHERE cr.business_id = v_business_id AND cr.status = 'open'
  ) THEN
    RETURN jsonb_build_object('success', false, 'message', 'La caja está cerrada. Cocina no puede iniciar sesión.');
  END IF;

  SELECT * INTO v_settings
  FROM public.business_kitchen_settings
  WHERE business_id = v_business_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'message', 'El administrador aún no ha configurado el PIN de cocina.');
  END IF;

  IF v_settings.locked_until IS NOT NULL AND v_settings.locked_until > now() THEN
    RETURN jsonb_build_object('success', false, 'message', 'Acceso temporalmente bloqueado. Intenta más tarde.');
  END IF;

  IF p_pin IS NULL OR p_pin !~ '^[0-9]{6,8}$'
     OR extensions.crypt(p_pin, v_settings.pin_hash) <> v_settings.pin_hash THEN
    UPDATE public.business_kitchen_settings
    SET failed_login_attempts = failed_login_attempts + 1,
        locked_until = CASE
          WHEN failed_login_attempts + 1 >= 5 THEN now() + interval '15 minutes'
          ELSE NULL
        END
    WHERE business_id = v_business_id;
    RETURN jsonb_build_object('success', false, 'message', 'PIN de cocina incorrecto.');
  END IF;

  UPDATE public.business_kitchen_settings
  SET failed_login_attempts = 0, locked_until = NULL
  WHERE business_id = v_business_id;

  v_session_token := encode(extensions.gen_random_bytes(32), 'hex');
  v_expires_at := now() + interval '12 hours';
  INSERT INTO public.business_kitchen_sessions (business_id, token_hash, expires_at)
  VALUES (
    v_business_id,
    encode(extensions.digest(v_session_token, 'sha256'), 'hex'),
    v_expires_at
  );

  RETURN jsonb_build_object(
    'success', true,
    'session_token', v_session_token,
    'expires_at', v_expires_at
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.business_kitchen_session_valid(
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
  IF p_session_token IS NULL OR p_session_token !~ '^[0-9a-f]{64}$' THEN
    RETURN false;
  END IF;

  SELECT b.id INTO v_business_id
  FROM public.businesses b
  WHERE b.slug = lower(trim(COALESCE(p_slug, '')))
    AND b.is_active = true;

  IF v_business_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.cash_registers cr
    WHERE cr.business_id = v_business_id AND cr.status = 'open'
  ) THEN
    RETURN false;
  END IF;

  RETURN EXISTS (
    SELECT 1 FROM public.business_kitchen_sessions s
    WHERE s.business_id = v_business_id
      AND s.token_hash = encode(extensions.digest(p_session_token, 'sha256'), 'hex')
      AND s.revoked_at IS NULL
      AND s.expires_at > now()
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.get_business_kitchen_orders(
  p_slug TEXT,
  p_session_token TEXT
)
RETURNS SETOF JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_business_id UUID;
BEGIN
  IF NOT public.business_kitchen_session_valid(p_slug, p_session_token) THEN
    RAISE EXCEPTION 'La sesión de cocina expiró o la caja está cerrada. Ingresa nuevamente.';
  END IF;

  SELECT b.id INTO v_business_id
  FROM public.businesses b
  WHERE b.slug = lower(trim(p_slug)) AND b.is_active = true;

  RETURN QUERY
  SELECT jsonb_build_object(
    'id', o.id,
    'order_number', o.order_number,
    'table_number', t.table_number,
    'status', o.status,
    'created_at', o.created_at,
    'notes', o.notes,
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', oi.id,
        'product_name', oi.product_name,
        'quantity', oi.quantity,
        'size', oi.size,
        'flavor', oi.flavor,
        'notes', oi.notes,
        'toppings', COALESCE((
          SELECT jsonb_agg(jsonb_build_object(
            'id', oit.id,
            'topping_name', oit.topping_name
          ))
          FROM public.order_item_toppings oit
          WHERE oit.order_item_id = oi.id
        ), '[]'::jsonb)
      ) ORDER BY oi.created_at)
      FROM public.order_items oi
      WHERE oi.order_id = o.id
    ), '[]'::jsonb)
  )
  FROM public.orders o
  LEFT JOIN public.tables t
    ON t.id = o.table_id AND t.business_id = v_business_id
  WHERE o.business_id = v_business_id
    AND o.status IN ('pending', 'preparing', 'ready')
  ORDER BY o.created_at ASC;
END;
$$;

CREATE OR REPLACE FUNCTION public.update_business_kitchen_order_status(
  p_slug TEXT,
  p_session_token TEXT,
  p_order_id UUID,
  p_status TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_business_id UUID;
  v_current_status TEXT;
BEGIN
  IF NOT public.business_kitchen_session_valid(p_slug, p_session_token) THEN
    RAISE EXCEPTION 'La sesión de cocina expiró o la caja está cerrada. Ingresa nuevamente.';
  END IF;
  IF p_status NOT IN ('preparing', 'ready') THEN
    RAISE EXCEPTION 'El estado solicitado no es válido para cocina.';
  END IF;

  SELECT b.id INTO v_business_id
  FROM public.businesses b
  WHERE b.slug = lower(trim(p_slug)) AND b.is_active = true;

  SELECT o.status INTO v_current_status
  FROM public.orders o
  WHERE o.id = p_order_id AND o.business_id = v_business_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'La comanda no existe en este negocio.';
  END IF;
  IF (p_status = 'preparing' AND v_current_status <> 'pending')
     OR (p_status = 'ready' AND v_current_status <> 'preparing') THEN
    RAISE EXCEPTION 'La comanda cambió de estado. Actualiza la lista e intenta nuevamente.';
  END IF;

  UPDATE public.orders
  SET status = p_status, updated_at = now()
  WHERE id = p_order_id AND business_id = v_business_id;

  RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION public.revoke_business_kitchen_sessions_on_cash_close()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF OLD.status = 'open' AND NEW.status = 'closed' THEN
    UPDATE public.business_kitchen_sessions
    SET revoked_at = COALESCE(revoked_at, now())
    WHERE business_id = NEW.business_id AND revoked_at IS NULL;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS revoke_kitchen_sessions_when_cash_closes ON public.cash_registers;
CREATE TRIGGER revoke_kitchen_sessions_when_cash_closes
  AFTER UPDATE OF status ON public.cash_registers
  FOR EACH ROW
  EXECUTE FUNCTION public.revoke_business_kitchen_sessions_on_cash_close();

REVOKE ALL ON FUNCTION public.set_business_kitchen_pin(UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.business_kitchen_sign_in(TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.business_kitchen_session_valid(TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_business_kitchen_orders(TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.update_business_kitchen_order_status(TEXT, TEXT, UUID, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.revoke_business_kitchen_sessions_on_cash_close() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.set_business_kitchen_pin(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.business_kitchen_sign_in(TEXT, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.business_kitchen_session_valid(TEXT, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_business_kitchen_orders(TEXT, TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.update_business_kitchen_order_status(TEXT, TEXT, UUID, TEXT)
  TO anon, authenticated;

COMMIT;
