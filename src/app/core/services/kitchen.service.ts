import { DOCUMENT } from '@angular/common';
import { Injectable, inject, signal } from '@angular/core';
import { SupabaseClientService } from './supabase-client.service';
import { BusinessService } from './business.service';
import { ToastService } from './toast.service';

export type KitchenOrderStatus = 'pending' | 'preparing' | 'ready';

export interface KitchenOrderItem {
  id: string;
  product_name: string;
  quantity: number;
  size: string | null;
  flavor: string | null;
  notes: string | null;
  toppings: { id: string; topping_name: string }[];
}

export interface KitchenOrder {
  id: string;
  order_number: number;
  table_number: number | null;
  customer_name: string | null;
  status: KitchenOrderStatus;
  created_at: string;
  notes: string | null;
  items: KitchenOrderItem[];
}

interface KitchenOrderRow {
  id: string;
  order_number: number;
  table_number: number | null;
  customer_name: string | null;
  status: KitchenOrderStatus;
  created_at: string;
  notes: string | null;
  items: KitchenOrderItem[];
}

@Injectable({
  providedIn: 'root',
})
export class KitchenService {
  private readonly supabase = inject(SupabaseClientService).instance;
  private readonly business = inject(BusinessService);
  private readonly toast = inject(ToastService);
  private readonly document = inject(DOCUMENT);
  private activeBusinessSlug = '';
  readonly sessionToken = signal<string | null>(null);

  async signIn(pin: string): Promise<boolean> {
    if (!/^\d{6,8}$/.test(pin)) {
      this.toast.error('El PIN debe tener entre 6 y 8 dígitos.');
      return false;
    }

    try {
      const { data, error } = await this.supabase.rpc('business_kitchen_sign_in', {
        p_slug: this.business.branding().slug,
        p_pin: pin,
      });
      if (error) throw error;
      if (data?.success !== true || typeof data.session_token !== 'string') {
        this.toast.error(data?.message || 'No se pudo validar el PIN de cocina.');
        return false;
      }

      this.sessionToken.set(data.session_token);
      this.saveSessionToken(data.session_token);
      this.toast.success('Acceso a cocina habilitado.');
      return true;
    } catch (error: unknown) {
      const message = error instanceof Error ? error.message : 'Error al ingresar a cocina.';
      this.toast.error(message);
      return false;
    }
  }

  async hasValidSession(): Promise<boolean> {
    const token = this.getSessionToken();
    if (!token) return false;

    const { data, error } = await this.supabase.rpc('business_kitchen_session_valid', {
      p_slug: this.business.branding().slug,
      p_session_token: token,
    });
    if (error) throw error;
    if (data !== true) this.clearSession();
    return data === true;
  }

  async loadOrders(): Promise<KitchenOrder[]> {
    const token = this.getSessionToken();
    if (!token) throw new Error('La sesión de cocina expiró. Ingresa nuevamente con el PIN.');

    const { data, error } = await this.supabase.rpc('get_business_kitchen_orders', {
      p_slug: this.business.branding().slug,
      p_session_token: token,
    });
    if (error) throw error;

    return ((data || []) as KitchenOrderRow[]).map((order) => ({
      id: order.id,
      order_number: Number(order.order_number),
      table_number: order.table_number === null ? null : Number(order.table_number),
      customer_name: order.customer_name,
      status: order.status,
      created_at: order.created_at,
      notes: order.notes,
      items: order.items || [],
    }));
  }

  async updateOrderStatus(orderId: string, status: 'preparing' | 'ready'): Promise<boolean> {
    const token = this.getSessionToken();
    if (!token) {
      this.toast.error('La sesión de cocina expiró. Ingresa nuevamente con el PIN.');
      return false;
    }

    try {
      const { error } = await this.supabase.rpc('update_business_kitchen_order_status', {
        p_slug: this.business.branding().slug,
        p_session_token: token,
        p_order_id: orderId,
        p_status: status,
      });
      if (error) throw error;
      this.toast.success(status === 'ready' ? 'Comanda marcada como lista.' : 'Comanda en preparación.');
      return true;
    } catch (error: unknown) {
      const message = error instanceof Error ? error.message : 'No se pudo actualizar la comanda.';
      this.toast.error(message);
      return false;
    }
  }

  async savePin(pin: string): Promise<boolean> {
    if (!/^\d{6,8}$/.test(pin)) {
      this.toast.error('El PIN debe tener entre 6 y 8 dígitos.');
      return false;
    }

    try {
      const { error } = await this.supabase.rpc('set_business_kitchen_pin', {
        p_business_id: this.business.branding().id,
        p_pin: pin,
      });
      if (error) throw error;
      this.toast.success('PIN de cocina guardado.');
      return true;
    } catch (error: unknown) {
      const message = error instanceof Error ? error.message : 'No se pudo guardar el PIN de cocina.';
      this.toast.error(message);
      return false;
    }
  }

  clearSession(): void {
    if (this.activeBusinessSlug) {
      try {
        this.document.defaultView?.sessionStorage.removeItem(this.storageKey(this.activeBusinessSlug));
      } catch (error: unknown) {
        console.error('No se pudo borrar la sesión local de cocina:', error);
      }
    }
    this.sessionToken.set(null);
  }

  private getSessionToken(): string | null {
    const slug = this.business.branding().slug;
    if (this.activeBusinessSlug !== slug) {
      this.activeBusinessSlug = slug;
      try {
        this.sessionToken.set(
          this.document.defaultView?.sessionStorage.getItem(this.storageKey(slug)) ?? null
        );
      } catch (error: unknown) {
        console.error('No se pudo recuperar la sesión local de cocina:', error);
        this.sessionToken.set(null);
      }
    }
    return this.sessionToken();
  }

  private saveSessionToken(token: string): void {
    const slug = this.business.branding().slug;
    this.activeBusinessSlug = slug;
    try {
      this.document.defaultView?.sessionStorage.setItem(this.storageKey(slug), token);
    } catch (error: unknown) {
      console.error('No se pudo guardar la sesión de cocina en el dispositivo:', error);
      this.toast.warning('La sesión de cocina solo estará disponible hasta que cierres esta pestaña.');
    }
  }

  private storageKey(slug: string): string {
    return `develoyer-kitchen-session:${slug}`;
  }
}
