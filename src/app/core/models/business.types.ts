export interface BusinessBranding {
  id: string;
  name: string;
  slug: string;
  business_type: string;
  logo_url: string | null;
  primary_color: string;
  secondary_color: string;
}

export type BusinessBrandingUpdate = Pick<
  BusinessBranding,
  'name' | 'business_type' | 'logo_url' | 'primary_color' | 'secondary_color'
>;

export const BUSINESS_CATEGORY_OPTIONS = [
  'Restaurante',
  'Cafetería',
  'Heladería',
] as const;

export type BusinessModule =
  | 'tables'
  | 'kitchen'
  | 'orders'
  | 'payments'
  | 'products'
  | 'cash'
  | 'reports'
  | 'supplier-expenses'
  | 'toppings'
  | 'sizes'
  | 'photos'
  | 'flavors';
