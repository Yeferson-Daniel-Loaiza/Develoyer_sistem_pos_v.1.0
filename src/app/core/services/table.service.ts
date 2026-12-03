import { Injectable, inject, signal } from '@angular/core';
import { SupabaseClientService } from './supabase-client.service';
import { ToastService } from './toast.service';
import { DiningTable, TableStatus } from '../models/pos.types';
import { BusinessService } from './business.service';
import { AuthService } from '../auth/auth.service';

@Injectable({
  providedIn: 'root',
})
export class TableService {
  private readonly supabase = inject(SupabaseClientService).instance;
  private readonly toast = inject(ToastService);
  private readonly business = inject(BusinessService);
  private readonly auth = inject(AuthService);

  readonly tables = signal<DiningTable[]>([]);
  readonly isLoading = signal(false);
  readonly loadError = signal('');

  async loadTables(): Promise<DiningTable[]> {
    this.isLoading.set(true);
    this.loadError.set('');
    try {
      const response = this.auth.isAdmin()
        ? await this.supabase
            .from('tables')
            .select('*')
            .eq('business_id', this.business.branding().id)
            .eq('is_active', true)
            .order('table_number')
        : await this.supabase.rpc('get_business_employee_tables', {
            p_slug: this.business.branding().slug,
            p_session_token: this.auth.employeeSessionToken(),
          });
      const { data, error } = response;

      if (error) throw error;

      const list: DiningTable[] = (data ?? []).map((t: {
        id: string;
        table_number: number;
        status: string;
        created_at: string;
      }) => ({
        id: t.id,
        table_number: t.table_number,
        status: t.status as TableStatus,
        created_at: t.created_at,
      }));

      this.tables.set(list);
      return list;
    } catch (err: unknown) {
      console.warn('Error al cargar mesas:', err);
      this.tables.set([]);
      this.loadError.set(err instanceof Error ? err.message : 'No se pudieron cargar las mesas.');
      return [];
    } finally {
      this.isLoading.set(false);
    }
  }

  async updateTableStatus(tableId: string, status: TableStatus): Promise<boolean> {
    try {
      const { error } = await this.supabase
        .from('tables')
        .update({ status })
        .eq('id', tableId);

      if (error) throw error;

      this.tables.update((current) =>
        current.map((t) => (t.id === tableId ? { ...t, status } : t))
      );
      return true;
    } catch (err) {
      console.error('Error actualizando estado de mesa:', err);
      return false;
    }
  }

  async addTable(): Promise<boolean> {
    const businessId = this.business.branding().id;
    if (!businessId) {
      this.toast.error('No se ha cargado el comercio para agregar una mesa.');
      return false;
    }

    try {
      const { data: existingTables, error: loadError } = await this.supabase
        .from('tables')
        .select('table_number')
        .eq('business_id', businessId)
        .order('table_number', { ascending: false });
      if (loadError) throw loadError;

      const nextTableNumber = (existingTables?.[0]?.table_number ?? 0) + 1;
      const { error } = await this.supabase
        .from('tables')
        .insert({
          business_id: businessId,
          table_number: nextTableNumber,
          status: 'available',
        });
      if (error) throw error;

      this.toast.success(`Mesa ${nextTableNumber} agregada.`);
      await this.loadTables();
      return true;
    } catch (error: unknown) {
      const message = error instanceof Error ? error.message : 'No se pudo agregar la mesa.';
      console.error('Error agregando mesa:', error);
      this.toast.error(message, 'No se pudo agregar la mesa');
      return false;
    }
  }

  async removeTable(tableId: string): Promise<boolean> {
    const businessId = this.business.branding().id;
    const table = this.tables().find((item) => item.id === tableId);
    if (!businessId || !table) return false;
    if (table.status === 'occupied') {
      this.toast.warning('No se puede quitar una mesa ocupada. Finaliza primero su pedido.');
      return false;
    }

    try {
      const { data: activeOrder, error: orderError } = await this.supabase
        .from('orders')
        .select('id')
        .eq('business_id', businessId)
        .eq('table_id', tableId)
        .in('status', ['pending', 'preparing', 'ready', 'delivered'])
        .limit(1)
        .maybeSingle();
      if (orderError) throw orderError;
      if (activeOrder) {
        this.toast.warning('No se puede quitar una mesa que tiene un pedido activo.');
        return false;
      }

      const { data, error } = await this.supabase
        .from('tables')
        .update({ is_active: false })
        .eq('id', tableId)
        .eq('business_id', businessId)
        .eq('is_active', true)
        .select('id')
        .maybeSingle();
      if (error) throw error;
      if (!data) {
        this.toast.warning('La mesa ya no está disponible. Actualiza la lista e inténtalo de nuevo.');
        await this.loadTables();
        return false;
      }

      this.toast.success(`Mesa ${table.table_number} retirada. El historial de pedidos se conserva.`);
      await this.loadTables();
      return true;
    } catch (error: unknown) {
      const message = error instanceof Error ? error.message : 'No se pudo quitar la mesa.';
      console.error('Error retirando mesa:', error);
      this.toast.error(message, 'No se pudo quitar la mesa');
      return false;
    }
  }
}
