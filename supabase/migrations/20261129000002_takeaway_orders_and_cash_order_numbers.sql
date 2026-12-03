BEGIN;

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS cash_register_id UUID REFERENCES public.cash_registers(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS order_type TEXT NOT NULL DEFAULT 'dine_in',
  ADD COLUMN IF NOT EXISTS customer_name TEXT,
  ADD COLUMN IF NOT EXISTS customer_phone TEXT;

ALTER TABLE public.orders
  DROP CONSTRAINT IF EXISTS orders_order_type_check,
  ADD CONSTRAINT orders_order_type_check
    CHECK (order_type IN ('dine_in', 'takeaway')),
  DROP CONSTRAINT IF EXISTS orders_takeaway_customer_name_check,
  ADD CONSTRAINT orders_takeaway_customer_name_check
    CHECK (
      order_type <> 'takeaway'
      OR length(trim(COALESCE(customer_name, ''))) BETWEEN 2 AND 80
    ),
  DROP CONSTRAINT IF EXISTS orders_customer_phone_check,
  ADD CONSTRAINT orders_customer_phone_check
    CHECK (
      customer_phone IS NULL
      OR length(trim(customer_phone)) BETWEEN 7 AND 20
    );

UPDATE public.orders o
SET cash_register_id = cr.id
FROM public.cash_registers cr
WHERE o.cash_register_id IS NULL
  AND cr.business_id = o.business_id
  AND o.created_at >= cr.opened_at
  AND (cr.closed_at IS NULL OR o.created_at < cr.closed_at);

ALTER TABLE public.orders
  ALTER COLUMN order_number DROP IDENTITY IF EXISTS,
  ALTER COLUMN order_number DROP DEFAULT,
  DROP CONSTRAINT IF EXISTS orders_order_number_key;

CREATE UNIQUE INDEX IF NOT EXISTS orders_cash_register_number_key
  ON public.orders (cash_register_id, order_number)
  WHERE cash_register_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.require_open_cash_register_for_order()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_register_id UUID;
  v_order_number BIGINT;
BEGIN
  IF NEW.business_id IS NULL THEN
    RAISE EXCEPTION 'No se pudo identificar el negocio para validar la caja.';
  END IF;

  SELECT cr.id INTO v_register_id
  FROM public.cash_registers cr
  WHERE cr.business_id = NEW.business_id
    AND cr.status = 'open'
  ORDER BY cr.opened_at DESC
  LIMIT 1
  FOR UPDATE;

  IF v_register_id IS NULL THEN
    RAISE EXCEPTION 'No se pueden crear pedidos porque no hay una caja abierta.';
  END IF;

  SELECT COALESCE(MAX(o.order_number), 0) + 1
  INTO v_order_number
  FROM public.orders o
  WHERE o.cash_register_id = v_register_id;

  NEW.cash_register_id := v_register_id;
  NEW.order_number := v_order_number;
  RETURN NEW;
END;
$$;

DROP FUNCTION IF EXISTS public.create_business_employee_order(TEXT, TEXT, UUID, TEXT, JSONB);
CREATE FUNCTION public.create_business_employee_order(
  p_slug TEXT,
  p_session_token TEXT,
  p_table_id UUID,
  p_notes TEXT,
  p_items JSONB,
  p_order_type TEXT DEFAULT 'dine_in',
  p_customer_name TEXT DEFAULT NULL,
  p_customer_phone TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_business_id UUID;
  v_order_result JSONB;
  v_customer_name TEXT;
  v_customer_phone TEXT;
BEGIN
  SELECT b.id INTO v_business_id
  FROM public.businesses b
  JOIN public.business_salon_access sa ON sa.business_id = b.id AND sa.access_enabled
  WHERE b.slug = lower(trim(p_slug))
    AND b.is_active;

  IF v_business_id IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.employee_sessions s
    JOIN public.employees e ON e.id = s.employee_id
    WHERE s.business_id = v_business_id
      AND s.token_hash = encode(extensions.digest(COALESCE(p_session_token, ''), 'sha256'), 'hex')
      AND s.revoked_at IS NULL
      AND s.expires_at > now()
      AND e.business_id = v_business_id
      AND e.is_active
  ) THEN
    RAISE EXCEPTION 'El acceso a este negocio no es válido o está cerrado.';
  END IF;

  IF p_order_type NOT IN ('dine_in', 'takeaway') THEN
    RAISE EXCEPTION 'El tipo de pedido no es válido.';
  END IF;
  IF p_order_type = 'dine_in' AND p_table_id IS NULL THEN
    RAISE EXCEPTION 'Selecciona una mesa o marca el pedido como para llevar.';
  END IF;
  IF p_order_type = 'takeaway' AND p_table_id IS NOT NULL THEN
    RAISE EXCEPTION 'Un pedido para llevar no puede tener una mesa asignada.';
  END IF;

  v_customer_name := NULLIF(trim(COALESCE(p_customer_name, '')), '');
  v_customer_phone := NULLIF(trim(COALESCE(p_customer_phone, '')), '');
  IF p_order_type = 'takeaway'
    AND (v_customer_name IS NULL OR length(v_customer_name) NOT BETWEEN 2 AND 80) THEN
    RAISE EXCEPTION 'Ingresa el nombre del cliente para identificar el pedido para llevar.';
  END IF;
  IF v_customer_phone IS NOT NULL
    AND (
      length(v_customer_phone) NOT BETWEEN 7 AND 20
      OR v_customer_phone !~ '^[+0-9][0-9 ()-]*$'
    ) THEN
    RAISE EXCEPTION 'El teléfono del cliente no es válido.';
  END IF;

  IF p_table_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.tables
    WHERE id = p_table_id
      AND business_id = v_business_id
      AND is_active
  ) THEN
    RAISE EXCEPTION 'La mesa seleccionada no está activa o no pertenece a este negocio.';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'El pedido debe contener al menos un producto.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM jsonb_array_elements(p_items) item
    LEFT JOIN public.products p
      ON p.id = (item->>'product_id')::UUID
      AND p.business_id = v_business_id
      AND p.is_active
    WHERE p.id IS NULL
  ) THEN
    RAISE EXCEPTION 'Todos los productos deben estar activos y pertenecer a este negocio.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM jsonb_array_elements(p_items) item
    CROSS JOIN LATERAL jsonb_array_elements_text(COALESCE(item->'topping_ids', '[]'::jsonb)) topping_id
    LEFT JOIN public.toppings t
      ON t.id = topping_id.value::UUID
      AND t.business_id = v_business_id
      AND t.is_active
    WHERE t.id IS NULL
  ) THEN
    RAISE EXCEPTION 'Todos los toppings deben estar activos y pertenecer a este negocio.';
  END IF;

  v_order_result := public.create_employee_order(p_session_token, p_table_id, p_notes, p_items);

  UPDATE public.orders
  SET order_type = p_order_type,
      customer_name = CASE WHEN p_order_type = 'takeaway' THEN v_customer_name ELSE NULL END,
      customer_phone = CASE WHEN p_order_type = 'takeaway' THEN v_customer_phone ELSE NULL END
  WHERE id = (v_order_result->>'order_id')::UUID
    AND business_id = v_business_id;

  RETURN v_order_result;
END;
$$;

REVOKE ALL ON FUNCTION public.create_business_employee_order(TEXT, TEXT, UUID, TEXT, JSONB, TEXT, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_business_employee_order(TEXT, TEXT, UUID, TEXT, JSONB, TEXT, TEXT, TEXT) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_business_employee_orders(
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
  v_employee_id UUID;
BEGIN
  SELECT b.id INTO v_business_id
  FROM public.businesses b
  JOIN public.business_salon_access sa ON sa.business_id = b.id AND sa.access_enabled
  WHERE b.slug = lower(trim(p_slug))
    AND b.is_active;

  SELECT e.id INTO v_employee_id
  FROM public.employee_sessions s
  JOIN public.employees e ON e.id = s.employee_id
  WHERE s.business_id = v_business_id
    AND s.token_hash = encode(extensions.digest(COALESCE(p_session_token, ''), 'sha256'), 'hex')
    AND s.revoked_at IS NULL
    AND s.expires_at > now()
    AND e.business_id = v_business_id
    AND e.is_active;

  IF v_business_id IS NULL OR v_employee_id IS NULL THEN
    RAISE EXCEPTION 'El acceso a este negocio no es válido o está cerrado.';
  END IF;

  RETURN QUERY
  SELECT jsonb_build_object(
    'id', o.id,
    'order_number', o.order_number,
    'table_id', o.table_id,
    'employee_id', o.employee_id,
    'order_type', o.order_type,
    'customer_name', o.customer_name,
    'customer_phone', o.customer_phone,
    'status', o.status,
    'payment_status', o.payment_status,
    'subtotal', o.subtotal,
    'discount', o.discount,
    'total', o.total,
    'notes', o.notes,
    'created_at', o.created_at,
    'updated_at', o.updated_at,
    'completed_at', o.completed_at,
    'delivered_at', o.delivered_at,
    'cancelled_at', o.cancelled_at,
    'table_info', CASE
      WHEN t.id IS NULL THEN NULL
      ELSE jsonb_build_object(
        'id', t.id,
        'table_number', t.table_number,
        'status', t.status,
        'created_at', t.created_at
      )
    END,
    'employee_info', jsonb_build_object('id', e.id, 'full_name', e.full_name),
    'items', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', oi.id,
        'order_id', oi.order_id,
        'product_id', oi.product_id,
        'product_name', oi.product_name,
        'quantity', oi.quantity,
        'unit_price', oi.unit_price,
        'subtotal', oi.subtotal,
        'size', oi.size,
        'flavor', oi.flavor,
        'notes', oi.notes,
        'created_at', oi.created_at,
        'toppings', COALESCE((
          SELECT jsonb_agg(jsonb_build_object(
            'id', oit.id,
            'order_item_id', oit.order_item_id,
            'topping_id', oit.topping_id,
            'topping_name', oit.topping_name,
            'price', oit.price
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
  LEFT JOIN public.tables t ON t.id = o.table_id AND t.business_id = v_business_id
  JOIN public.employees e ON e.id = o.employee_id
  WHERE o.business_id = v_business_id
    AND o.employee_id = v_employee_id
    AND o.status <> 'cancelled'
  ORDER BY o.created_at DESC
  LIMIT 25;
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
  WHERE b.slug = lower(trim(p_slug))
    AND b.is_active;

  RETURN QUERY
  SELECT jsonb_build_object(
    'id', o.id,
    'order_number', o.order_number,
    'table_number', t.table_number,
    'order_type', o.order_type,
    'customer_name', o.customer_name,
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
  LEFT JOIN public.tables t ON t.id = o.table_id AND t.business_id = v_business_id
  WHERE o.business_id = v_business_id
    AND o.status IN ('pending', 'preparing', 'ready')
  ORDER BY o.created_at ASC;
END;
$$;

REVOKE ALL ON FUNCTION public.get_business_kitchen_orders(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_business_kitchen_orders(TEXT, TEXT) TO anon, authenticated;

COMMIT;
