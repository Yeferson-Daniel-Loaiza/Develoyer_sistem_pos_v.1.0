import { Component, inject, OnDestroy, OnInit, signal } from '@angular/core';
import { CommonModule } from '@angular/common';
import { Router } from '@angular/router';
import { BusinessService } from '../../core/services/business.service';
import { KitchenOrder, KitchenService } from '../../core/services/kitchen.service';
import { NotificationSoundService } from '../../core/services/notification-sound.service';
import { ToastService } from '../../core/services/toast.service';

@Component({
  selector: 'app-kitchen-orders',
  standalone: true,
  imports: [CommonModule],
  template: `
    <div class="min-h-screen bg-surface-container-low p-4 sm:p-6">
      <header class="mx-auto mb-6 flex max-w-7xl items-center justify-between gap-4">
        <div>
          <p class="text-xs font-bold uppercase tracking-wider text-secondary">Área de cocina</p>
          <h1 class="text-2xl font-extrabold text-primary">{{ business.branding().name }}</h1>
          <p class="text-sm text-on-surface-variant">Comandas pendientes y en preparación</p>
        </div>
        <button
          type="button"
          (click)="signOut()"
          class="rounded-xl border border-outline-variant bg-white px-4 py-2 text-sm font-bold text-primary hover:bg-surface-container"
        >
          Salir de cocina
        </button>
      </header>

      <main class="mx-auto max-w-7xl">
        @if (loadError()) {
          <div class="mb-4 rounded-xl border border-rose-200 bg-rose-50 p-4 text-sm text-rose-800" role="alert">
            {{ loadError() }}
            <button type="button" (click)="refresh()" class="ml-2 font-bold underline">Reintentar</button>
          </div>
        }

        @if (isLoading() && orders().length === 0) {
          <p class="py-12 text-center text-sm text-outline">Cargando comandas...</p>
        } @else if (orders().length === 0 && !loadError()) {
          <div class="rounded-2xl border border-outline-variant/40 bg-white p-12 text-center">
            <span class="material-symbols-outlined text-5xl text-outline">soup_kitchen</span>
            <h2 class="mt-2 text-lg font-bold text-primary">No hay comandas pendientes</h2>
            <p class="mt-1 text-sm text-on-surface-variant">Las nuevas comandas aparecerán aquí automáticamente.</p>
          </div>
        } @else {
          <div class="grid gap-4 sm:grid-cols-2 xl:grid-cols-3">
            @for (order of orders(); track order.id) {
              <article class="overflow-hidden rounded-2xl border border-outline-variant/40 bg-white shadow-sm">
                <header class="flex items-center justify-between gap-3 bg-primary-container p-4 text-white">
                  <div>
                    <p class="text-xs font-semibold text-secondary-fixed">COMANDA</p>
                    <h2 class="text-xl font-extrabold">#{{ padNumber(order.order_number) }}</h2>
                  </div>
                  <div class="text-right">
                    <p class="text-xs font-semibold text-secondary-fixed">{{ order.table_number ? 'MESA' : 'PEDIDO' }}</p>
                    <p class="text-xl font-extrabold">{{ order.table_number || 'Para llevar' }}</p>
                    @if (order.customer_name) {
                      <p class="mt-1 text-sm font-bold">{{ order.customer_name }}</p>
                    }
                  </div>
                </header>

                <div class="space-y-3 p-4">
                  <p class="text-xs font-bold uppercase tracking-wide"
                    [ngClass]="order.status === 'ready' ? 'text-emerald-700' : order.status === 'preparing' ? 'text-amber-700' : 'text-rose-700'">
                    {{ statusLabel(order.status) }} · {{ formatTime(order.created_at) }}
                  </p>

                  @for (item of order.items; track item.id) {
                    <div class="rounded-xl border border-outline-variant/30 bg-surface-container-low p-3">
                      <p class="text-base font-extrabold text-on-surface">
                        {{ item.quantity }} × {{ item.product_name }}
                      </p>
                      @if (item.size || item.flavor) {
                        <p class="mt-1 text-sm text-on-surface-variant">
                          {{ item.size }}{{ item.size && item.flavor ? ' · ' : '' }}{{ item.flavor }}
                        </p>
                      }
                      @if (item.toppings.length > 0) {
                        <p class="mt-2 text-sm font-semibold text-pink-800">
                          Toppings: {{ toppingNames(item) }}
                        </p>
                      }
                      @if (item.notes) {
                        <p class="mt-2 rounded-lg bg-amber-50 p-2 text-sm font-semibold text-amber-900">
                          Nota: {{ item.notes }}
                        </p>
                      }
                    </div>
                  }

                  @if (order.notes) {
                    <p class="rounded-xl bg-amber-50 p-3 text-sm text-amber-900">
                      <strong>Observación:</strong> {{ order.notes }}
                    </p>
                  }

                  @if (order.status === 'pending') {
                    <button
                      type="button"
                      (click)="updateStatus(order, 'preparing')"
                      [disabled]="savingOrderId() === order.id"
                      class="w-full rounded-xl bg-amber-500 px-4 py-3 text-sm font-extrabold text-white hover:bg-amber-600 disabled:opacity-50"
                    >
                      {{ savingOrderId() === order.id ? 'Actualizando...' : 'INICIAR PREPARACIÓN' }}
                    </button>
                  } @else if (order.status === 'preparing') {
                    <button
                      type="button"
                      (click)="updateStatus(order, 'ready')"
                      [disabled]="savingOrderId() === order.id"
                      class="w-full rounded-xl bg-emerald-600 px-4 py-3 text-sm font-extrabold text-white hover:bg-emerald-700 disabled:opacity-50"
                    >
                      {{ savingOrderId() === order.id ? 'Actualizando...' : 'MARCAR COMO LISTO' }}
                    </button>
                  } @else {
                    <div class="rounded-xl bg-emerald-50 px-4 py-3 text-center text-sm font-extrabold text-emerald-800">
                      LISTO PARA ENTREGAR
                    </div>
                  }
                </div>
              </article>
            }
          </div>
        }
      </main>
    </div>
  `,
})
export class KitchenOrdersComponent implements OnInit, OnDestroy {
  readonly business = inject(BusinessService);
  private readonly kitchen = inject(KitchenService);
  private readonly sound = inject(NotificationSoundService);
  private readonly toast = inject(ToastService);
  private readonly router = inject(Router);

  readonly orders = signal<KitchenOrder[]>([]);
  readonly isLoading = signal(false);
  readonly loadError = signal('');
  readonly savingOrderId = signal<string | null>(null);
  private readonly knownOrderIds = new Set<string>();
  private refreshTimer: ReturnType<typeof setInterval> | null = null;

  ngOnInit(): void {
    void this.refresh(false);
    this.refreshTimer = setInterval(() => {
      if (document.visibilityState === 'visible') void this.refresh();
    }, 5000);
  }

  ngOnDestroy(): void {
    if (this.refreshTimer) clearInterval(this.refreshTimer);
  }

  async refresh(notifyOnNewOrder = true): Promise<void> {
    if (this.isLoading()) return;
    this.isLoading.set(true);
    this.loadError.set('');
    try {
      const orders = await this.kitchen.loadOrders();
      if (notifyOnNewOrder) {
        const newOrders = orders.filter((order) => !this.knownOrderIds.has(order.id));
        if (newOrders.length > 0) {
          this.sound.playNewOrder();
          this.toast.info(
            `${newOrders.length} nueva${newOrders.length === 1 ? '' : 's'} comanda${newOrders.length === 1 ? '' : 's'} recibida${newOrders.length === 1 ? '' : 's'}.`,
            'Nueva comanda'
          );
        }
      }
      orders.forEach((order) => this.knownOrderIds.add(order.id));
      this.orders.set(orders);
    } catch (error: unknown) {
      console.error('No se pudieron cargar las comandas de cocina:', error);
      const message = error instanceof Error ? error.message : 'No se pudieron cargar las comandas.';
      this.loadError.set(message);
      if (/sesión de cocina expiró|caja está cerrada/i.test(message)) {
        this.kitchen.clearSession();
        void this.router.navigate([this.business.kitchenLoginPath()]);
      }
    } finally {
      this.isLoading.set(false);
    }
  }

  async updateStatus(order: KitchenOrder, status: 'preparing' | 'ready'): Promise<void> {
    this.savingOrderId.set(order.id);
    try {
      if (await this.kitchen.updateOrderStatus(order.id, status)) {
        await this.refresh(false);
      }
    } finally {
      this.savingOrderId.set(null);
    }
  }

  signOut(): void {
    this.kitchen.clearSession();
    void this.router.navigate([this.business.kitchenLoginPath()]);
  }

  padNumber(value: number): string {
    return String(value).padStart(3, '0');
  }

  formatTime(value: string): string {
    return new Intl.DateTimeFormat('es-CO', {
      hour: '2-digit',
      minute: '2-digit',
    }).format(new Date(value));
  }

  statusLabel(status: KitchenOrder['status']): string {
    if (status === 'pending') return 'Pendiente';
    if (status === 'preparing') return 'En preparación';
    return 'Listo';
  }

  toppingNames(item: KitchenOrder['items'][number]): string {
    return item.toppings.map((topping) => topping.topping_name).join(', ');
  }
}
